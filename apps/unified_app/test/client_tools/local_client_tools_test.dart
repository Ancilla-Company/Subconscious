import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/client_tools/local_client_tools.dart';

final class _Sent {
  const _Sent(this.turnId, this.requestId, this.ok, this.result, this.error);
  final String turnId;
  final String requestId;
  final bool ok;
  final Object? result;
  final String? error;
}

final class _Socket implements EngineSocket {
  final List<List<ClientToolGroup>> registrations = <List<ClientToolGroup>>[];
  final List<_Sent> sent = <_Sent>[];

  @override
  void registerClientTools(List<ClientToolGroup> groups) =>
      registrations.add(groups);

  @override
  void sendClientToolResult({
    required String turnId,
    required String requestId,
    required bool ok,
    Object? result,
    String? error,
  }) => sent.add(_Sent(turnId, requestId, ok, result, error));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Provider extends ChangeNotifier implements LocalClientToolProvider {
  _Provider(this.group);

  @override
  final String group;
  bool available = true;

  /// Whether anybody listens (a protected member of ChangeNotifier).
  bool get isListened => hasListeners;
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? onCall;

  void set(bool value) {
    available = value;
    notifyListeners();
  }

  @override
  ClientToolGroup get registration => ClientToolGroup(
    group: group,
    title: group,
    tools: <ClientToolDefinition>[
      if (available)
        const ClientToolDefinition(
          id: 'tap',
          description: 'd',
          inputSchema: <String, dynamic>{'type': 'object'},
          operation: 'execute',
        ),
    ],
  );

  @override
  Future<Map<String, dynamic>> call(
    String toolId,
    Map<String, dynamic> arguments,
  ) async => onCall != null
      ? onCall!(toolId, arguments)
      : <String, dynamic>{'ok': true, 'tool': toolId, 'args': arguments};
}

void main() {
  late LocalClientToolHost host;
  late _Socket socket;
  late _Provider provider;

  setUp(() {
    host = LocalClientToolHost();
    socket = _Socket();
    provider = _Provider('android');
  });

  Future<bool> handle({
    String group = 'android',
    String? tool = 'tap',
    Object? arguments = const <String, dynamic>{'x': 1},
  }) => host.handle(
    socket: socket,
    turnId: 't1',
    requestId: 'r1',
    group: group,
    toolName: tool,
    arguments: arguments,
  );

  test('nothing is registered before a socket is attached', () {
    host.add(provider);
    expect(socket.registrations, isEmpty);
  });

  test('attach registers every group; a new socket registers them again', () {
    host.add(provider);
    host.attach(socket);
    expect(socket.registrations, hasLength(1));
    expect(socket.registrations.single.single.group, 'android');
    expect(socket.registrations.single.single.tools, hasLength(1));

    // The engine reconnected: a new socket has to be told again.
    final _Socket next = _Socket();
    host.attach(next);
    expect(next.registrations, hasLength(1));
    expect(next.registrations.single.single.tools, hasLength(1));
    expect(socket.registrations, hasLength(1), reason: 'old socket untouched');
  });

  test('an unavailable group is registered empty, which removes it', () {
    provider.available = false;
    host.add(provider);
    host.attach(socket);
    expect(socket.registrations.single.single.tools, isEmpty);
    expect(socket.registrations.single.single.group, 'android');
  });

  test('a change re-registers once and an unchanged state sends nothing', () {
    host.add(provider);
    host.attach(socket);
    provider.set(false);
    expect(socket.registrations, hasLength(2));
    expect(socket.registrations.last.single.tools, isEmpty);
    provider.set(false);
    expect(socket.registrations, hasLength(2), reason: 'same state, no resend');
    provider.set(true);
    expect(socket.registrations, hasLength(3));
    expect(socket.registrations.last.single.tools, hasLength(1));
  });

  test('detach stops registering; dispose releases providers', () {
    host.add(provider);
    host.attach(socket);
    host.detach();
    provider.set(false);
    expect(socket.registrations, hasLength(1));
    host.dispose();
    expect(host.providers, isEmpty);
    expect(provider.isListened, isFalse);
  });

  test('providerOfType finds the provider', () {
    host.add(provider);
    expect(host.providerOfType<_Provider>(), same(provider));
  });

  test('a request for a provider group runs the tool and answers ok with the result', () async {
    host.add(provider);
    expect(await handle(), isTrue);
    final _Sent sent = socket.sent.single;
    expect(sent.turnId, 't1');
    expect(sent.requestId, 'r1');
    expect(sent.ok, isTrue);
    expect(sent.result, <String, dynamic>{
      'ok': true,
      'tool': 'tap',
      'args': <String, dynamic>{'x': 1},
    });
  });

  test('a tool-level failure keeps its error code inside an ok frame', () async {
    host.add(provider);
    provider.onCall = (String tool, Map<String, dynamic> args) async =>
        <String, dynamic>{'ok': false, 'error': 'no_control_session'};
    await handle();
    expect(socket.sent.single.ok, isTrue);
    expect(
      (socket.sent.single.result! as Map<String, dynamic>)['error'],
      'no_control_session',
    );
  });

  test('a group nobody owns is left for the next handler', () async {
    host.add(provider);
    expect(await handle(group: 'browser'), isFalse);
    expect(socket.sent, isEmpty);
  });

  test('unknown or unavailable tools are failed', () async {
    host.add(provider);
    expect(await handle(tool: 'nope'), isTrue);
    expect(socket.sent.last.ok, isFalse);
    expect(socket.sent.last.error, contains('not available'));

    provider.available = false;
    expect(await handle(), isTrue);
    expect(socket.sent.last.ok, isFalse);
  });

  test('malformed arguments are failed', () async {
    host.add(provider);
    expect(await handle(arguments: 'text'), isTrue);
    expect(socket.sent.single.ok, isFalse);
    expect(socket.sent.single.error, contains('malformed'));
  });

  test('missing arguments run with an empty map', () async {
    host.add(provider);
    await handle(arguments: null);
    expect(
      (socket.sent.single.result! as Map<String, dynamic>)['args'],
      isEmpty,
    );
  });

  test('a provider that throws fails the call instead of hanging it', () async {
    host.add(provider);
    provider.onCall = (String tool, Map<String, dynamic> args) async =>
        throw StateError('boom');
    expect(await handle(), isTrue);
    expect(socket.sent.single.ok, isFalse);
    expect(socket.sent.single.error, contains('boom'));
  });
}
