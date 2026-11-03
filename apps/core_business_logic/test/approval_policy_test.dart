import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Map<String, Object?> _json(ApprovalPolicy policy) =>
    jsonDecode(policy.encode()) as Map<String, Object?>;

void main() {
  group('ToolPolicy.fromJson', () {
    test('booleans are the old format: true asks, false allows', () {
      expect(ToolPolicy.fromJson(true), ToolPolicy.ask);
      expect(ToolPolicy.fromJson(false), ToolPolicy.allow);
    });

    test('strings are read ignoring case and spaces', () {
      expect(ToolPolicy.fromJson('off'), ToolPolicy.off);
      expect(ToolPolicy.fromJson(' Allow '), ToolPolicy.allow);
      expect(ToolPolicy.fromJson('ASK'), ToolPolicy.ask);
    });

    test('anything not understood asks, the safe side', () {
      for (final Object? value in <Object?>[
        null,
        0,
        1,
        '',
        'sometimes',
        <Object?>[],
        <String, Object?>{},
      ]) {
        expect(ToolPolicy.fromJson(value), ToolPolicy.ask, reason: '$value');
      }
    });
  });

  group('ApprovalPolicy.parse', () {
    test('missing or unreadable input asks for every operation', () {
      for (final Object? raw in <Object?>[
        null,
        '',
        '   ',
        'not json',
        '[]',
        'null',
        '1',
        <Object?>[],
      ]) {
        expect(
          ApprovalPolicy.parse(raw),
          const ApprovalPolicy(),
          reason: '$raw',
        );
      }
    });

    test('reads the old boolean shape', () {
      final ApprovalPolicy policy = ApprovalPolicy.parse(
        '{"create": true, "read": false, "update": true, "delete": false}',
      );
      expect(policy.create, ToolPolicy.ask);
      expect(policy.read, ToolPolicy.allow);
      expect(policy.update, ToolPolicy.ask);
      expect(policy.delete, ToolPolicy.allow);
    });

    test('reads the older query and mutation keys, and explicit keys win', () {
      final ApprovalPolicy policy = ApprovalPolicy.parse(
        '{"query": false, "mutation": false, "delete": true}',
      );
      expect(policy.read, ToolPolicy.allow);
      expect(policy.create, ToolPolicy.allow);
      expect(policy.update, ToolPolicy.allow);
      expect(policy.delete, ToolPolicy.ask);
    });

    test('a non-boolean legacy value asks', () {
      final ApprovalPolicy policy = ApprovalPolicy.parse(
        '{"query": 0, "mutation": false}',
      );
      expect(policy.read, ToolPolicy.ask);
      expect(policy.update, ToolPolicy.allow);
    });

    test('reads strings, per-tool policies and a decoded map', () {
      final ApprovalPolicy policy = ApprovalPolicy.parse(<String, Object?>{
        'read': 'allow',
        'update': 'off',
        'tools': <String, Object?>{'write_file': 'allow', 'bad': 'maybe'},
      });
      expect(policy.read, ToolPolicy.allow);
      expect(policy.update, ToolPolicy.off);
      expect(policy.tools['write_file'], ToolPolicy.allow);
      expect(policy.tools['bad'], ToolPolicy.ask);
      expect(policy.remembered, <String>['write_file']);
    });

    test('keeps keys it does not know so saving never drops them', () {
      final ApprovalPolicy policy = ApprovalPolicy.parse(
        '{"read": false, "futureKey": {"a": 1}}',
      );
      expect(_json(policy)['futureKey'], <String, Object?>{'a': 1});
    });
  });

  group('ApprovalPolicy.encode', () {
    test(
      'writes booleans while no operation is Off, so older apps can read it',
      () {
        final ApprovalPolicy policy = const ApprovalPolicy(
          read: ToolPolicy.allow,
        ).withOperation(ToolOperation.update, ToolPolicy.allow);
        expect(_json(policy), <String, Object?>{
          'create': true,
          'read': false,
          'update': false,
          'delete': true,
        });
      },
    );

    test('writes strings as soon as any operation is Off', () {
      final ApprovalPolicy policy = const ApprovalPolicy().withOperation(
        ToolOperation.update,
        ToolPolicy.off,
      );
      expect(_json(policy), <String, Object?>{
        'create': 'ask',
        'read': 'ask',
        'update': 'off',
        'delete': 'ask',
      });
    });

    test('per-tool policies are written as strings next to the booleans', () {
      final ApprovalPolicy policy = ApprovalPolicy(
        tools: <String, ToolPolicy>{'write_file': ToolPolicy.allow},
      );
      final Map<String, Object?> stored = _json(policy);
      expect(stored['update'], true);
      expect(stored['tools'], <String, Object?>{'write_file': 'allow'});
    });

    test('every shape survives a round trip', () {
      for (final String raw in <String>[
        '{"create": true, "read": false, "update": true, "delete": false}',
        '{"read": "allow", "update": "off", "delete": "ask", "create": "ask"}',
        '{"query": false, "mutation": true}',
        '{"update": true, "tools": {"a": "allow", "b": "off", "c": "ask"}}',
        '{"read": false, "other": [1, 2]}',
        '',
      ]) {
        final ApprovalPolicy once = ApprovalPolicy.parse(raw);
        expect(ApprovalPolicy.parse(once.encode()), once, reason: raw);
      }
    });

    test('withOperation changes one operation and keeps the rest', () {
      const ApprovalPolicy base = ApprovalPolicy(
        tools: <String, ToolPolicy>{'a': ToolPolicy.allow},
      );
      final ApprovalPolicy changed = base.withOperation(
        ToolOperation.delete,
        ToolPolicy.off,
      );
      expect(changed.delete, ToolPolicy.off);
      expect(changed.create, ToolPolicy.ask);
      expect(changed.tools, base.tools);
      expect(base.delete, ToolPolicy.ask);
    });
  });

  group('remembered permissions', () {
    http.Request? last;

    RestEngineClient client(Object body, {int status = 200}) =>
        RestEngineClient(
          baseUri: Uri.parse('http://127.0.0.1:1/api/v1/'),
          token: 't',
          client: MockClient((http.Request request) async {
            last = request;
            return http.Response(status == 204 ? '' : jsonEncode(body), status);
          }),
        );

    test('lists the tools a workspace always allows', () async {
      final List<RememberedPermission> list = await client(<Object>[
        <String, Object?>{
          'tool': 'run_command',
          'policy': 'allow',
          'operation': 'update',
        },
        <String, Object?>{'tool': 'write_file', 'policy': 'allow'},
      ]).listRememberedPermissions('ws-1');
      expect(last!.url.path, '/api/v1/workspaces/ws-1/permissions');
      expect(list.map((RememberedPermission p) => p.tool), <String>[
        'run_command',
        'write_file',
      ]);
      expect(list.first.operation, 'update');
      expect(list.last.operation, 'update'); // defaulted
      expect(list.first.policy, ToolPolicy.allow);
    });

    test('revoking escapes the tool name in the path', () async {
      await client(
        <String, Object?>{},
        status: 204,
      ).revokeRememberedPermission('ws-1', 'a/b c');
      expect(last!.method, 'DELETE');
      expect(
        last!.url.path,
        startsWith('/api/v1/workspaces/ws-1/permissions/'),
      );
      expect(last!.url.path, isNot(endsWith('/a/b c')));
      expect(last!.url.pathSegments.last, 'a/b c');
    });
  });

  group('approval answers on the socket', () {
    test('canRemember is read from the engine and false when absent', () {
      final TaskEvent? asked = parseTaskEvent(
        const WireFrame(
          type: 'tool.approval.request',
          id: 'turn-1',
          data: <String, dynamic>{
            'approval_id': 'a1',
            'tool_name': 'write_file',
            'arguments': <String, dynamic>{},
            'can_remember': true,
          },
        ),
      );
      expect((asked! as ToolApprovalRequested).request.canRemember, isTrue);
      final TaskEvent? old = parseTaskEvent(
        const WireFrame(
          type: 'tool.approval.request',
          id: 'turn-1',
          data: <String, dynamic>{
            'approval_id': 'a2',
            'tool_name': 'write_file',
            'arguments': <String, dynamic>{},
          },
        ),
      );
      expect((old! as ToolApprovalRequested).request.canRemember, isFalse);
    });
  });
}
