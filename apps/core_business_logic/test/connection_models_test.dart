import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

RestEngineClient clientWith(
  List<http.Request> seen,
  http.Response Function(http.Request request) respond,
) => RestEngineClient(
  baseUri: Uri.parse('http://127.0.0.1:1/api/v1/'),
  token: 'tok',
  client: MockClient((http.Request request) async {
    seen.add(request);
    return respond(request);
  }),
);

http.Response json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json'},
);

void main() {
  group('ConnectionEntry', () {
    test('parses the engine listing', () {
      final ConnectionEntry entry = ConnectionEntry.fromJson(<String, dynamic>{
        'id': 'c1',
        'label': 'Work Jira',
        'provider': 'atlassian',
        'authKind': 'oauth_mcp',
        'status': 'needs_sign_in',
        'apiBaseUrl': null,
        'allowedHosts': <String>['mcp.atlassian.com', '*.atlassian.net'],
        'mcpServer': 'Work Jira',
        'toolId': 'tool-1',
        'website': 'https://www.atlassian.com',
        'logoUrl': 'connections/c1/logo',
      });
      expect(entry.isOAuth, isTrue);
      expect(entry.needsSignIn, isTrue);
      expect(entry.isReady, isFalse);
      expect(entry.usesStoredCredential, isFalse);
      expect(entry.allowedHosts, hasLength(2));
      expect(entry.logoUrl, 'connections/c1/logo');
    });

    test('credential kinds and statuses', () {
      ConnectionEntry make(String kind, String status) =>
          ConnectionEntry.fromJson(<String, dynamic>{
            'id': 'c',
            'label': 'x',
            'authKind': kind,
            'status': status,
          });
      expect(make('api_key', 'needs_credential').usesStoredCredential, isTrue);
      expect(make('basic', 'ready').usesStoredCredential, isTrue);
      expect(make('none', 'ready').usesStoredCredential, isFalse);
      expect(make('bearer', 'needs_credential').needsCredential, isTrue);
      expect(make('bearer', 'disabled').isDisabled, isTrue);
    });

    test('an entry without an id is rejected', () {
      expect(
        () => ConnectionEntry.fromJson(<String, dynamic>{'label': 'x'}),
        throwsFormatException,
      );
    });
  });

  group('CredentialRequest', () {
    test('parses the credential.request frame without any secret field', () {
      final DateTime before = DateTime.now();
      final CredentialRequest request = CredentialRequest.tryParseFrame(
        <String, dynamic>{
          'request_id': 'r1',
          'connection_id': 'c1',
          'connection_name': 'GitHub',
          'auth_kind': 'basic',
          'needs_username': true,
          'website': 'https://github.com',
          'logo_url': 'connections/c1/logo',
          'expires_in': 600,
          'thread_uuid': 'th1',
        },
      )!;
      expect(request.requestId, 'r1');
      expect(request.connectionName, 'GitHub');
      expect(request.needsUsername, isTrue);
      expect(request.secretLabel, 'Password or token');
      expect(request.threadUuid, 'th1');
      expect(
        request.expiresAt!.isAfter(before.add(const Duration(seconds: 599))),
        isTrue,
      );
    });

    test('labels the secret by authentication kind', () {
      CredentialRequest of(String kind) => CredentialRequest(
        requestId: 'r',
        connectionId: 'c',
        connectionName: 'n',
        authKind: kind,
      );
      expect(of('api_key').secretLabel, 'API key');
      expect(of('bearer').secretLabel, 'Token');
    });

    test('frames missing an id are ignored', () {
      expect(CredentialRequest.tryParseFrame(<String, dynamic>{}), isNull);
      expect(
        CredentialRequest.tryParseFrame(<String, dynamic>{'request_id': 'r1'}),
        isNull,
      );
    });

    test('parses the pending list', () {
      final CredentialRequest request = CredentialRequest.fromJson(
        <String, dynamic>{
          'requestId': 'r9',
          'connectionId': 'c9',
          'connectionName': 'Linear',
          'authKind': 'api_key',
          'needsUsername': false,
          'expiresIn': 120,
        },
      );
      expect(request.requestId, 'r9');
      expect(request.authKind, 'api_key');
      expect(request.expiresAt, isNotNull);
    });
  });

  group('RestEngineClient connections', () {
    test('lists, creates and removes connections', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, (http.Request r) {
        if (r.method == 'GET') {
          return json(<Map<String, dynamic>>[
            <String, dynamic>{'id': 'c1', 'label': 'A', 'authKind': 'none', 'status': 'ready'},
          ]);
        }
        if (r.method == 'POST') {
          return json(<String, dynamic>{
            'id': 'c2',
            'label': 'B',
            'authKind': 'bearer',
            'status': 'needs_credential',
          }, 201);
        }
        return http.Response('', 204);
      });
      expect((await client.listConnections()).single.label, 'A');
      final ConnectionEntry created = await client.createConnection(
        const ConnectionRequest(
          label: 'B',
          authKind: 'bearer',
          apiBaseUrl: 'https://api.example.com',
          allowedHosts: <String>['*.example.com'],
        ),
      );
      expect(created.needsCredential, isTrue);
      final Map<String, dynamic> body =
          jsonDecode(seen.last.body) as Map<String, dynamic>;
      expect(body, <String, dynamic>{
        'label': 'B',
        'authKind': 'bearer',
        'apiBaseUrl': 'https://api.example.com',
        'allowedHosts': <String>['*.example.com'],
      });
      await client.deleteConnection('c 2');
      expect(seen.last.method, 'DELETE');
      expect(seen.last.url.path, '/api/v1/connections/c%202');
    });

    test('the secret is sent once and the answer carries none', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, (http.Request r) => json(
        <String, dynamic>{'id': 'c1', 'label': 'A', 'authKind': 'basic', 'status': 'ready'},
      ));
      final ConnectionEntry updated = await client.setConnectionSecret(
        'c1',
        secret: 'pw',
        username: 'amy',
      );
      expect(updated.isReady, isTrue);
      expect(seen.single.method, 'PUT');
      expect(seen.single.url.path, '/api/v1/connections/c1/secret');
      expect(jsonDecode(seen.single.body), <String, dynamic>{
        'secret': 'pw',
        'username': 'amy',
      });
      expect(seen.single.headers['Authorization'], 'Bearer tok');
    });

    test('credential requests: list, submit and cancel', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, (http.Request r) {
        if (r.method == 'GET') {
          return json(<Map<String, dynamic>>[
            <String, dynamic>{
              'requestId': 'r1',
              'connectionId': 'c1',
              'connectionName': 'GitHub',
              'authKind': 'bearer',
            },
          ]);
        }
        return json(<String, dynamic>{'status': 'stored'});
      });
      expect((await client.listPendingCredentials()).single.requestId, 'r1');
      await client.submitCredential('r1', secret: 's3cret');
      expect(seen.last.url.path, '/api/v1/credentials/r1/submit');
      expect(jsonDecode(seen.last.body), <String, dynamic>{'secret': 's3cret'});
      await client.cancelCredential('r1');
      expect(seen.last.url.path, '/api/v1/credentials/r1/cancel');
    });

    test('sign-in starts through the connection and the logo is an engine address', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, (http.Request r) => json(
        <String, dynamic>{'authId': 'a1', 'url': 'https://idp/authorize', 'status': 'pending'},
        202,
      ));
      final ToolAuthorizeResult result = await client.signInConnection('c1');
      expect(result.url, 'https://idp/authorize');
      expect(seen.single.url.path, '/api/v1/connections/c1/sign-in');
      expect(
        client.connectionLogoUri('connections/c1/logo').toString(),
        'http://127.0.0.1:1/api/v1/connections/c1/logo',
      );
    });
  });
}
