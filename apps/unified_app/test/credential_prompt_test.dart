import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/account/account_controller.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';
import 'package:unified_app/features/dashboard/presentation/views_mobile.dart';
import 'package:unified_app/features/hive/hive_runtime.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';
import 'package:unified_app/features/settings/presentation/settings_main_panel.dart';

import 'screen_helpers.dart';

const String _secret = 'ghp_TopSecretValue_123456';

final class _FakeSocket implements EngineSocket {
  final StreamController<WireFrame> controller =
      StreamController<WireFrame>.broadcast(sync: true);

  @override
  bool get isConnected => true;

  @override
  Stream<WireFrame> get frames => controller.stream;

  @override
  Future<void> connect() async {}

  @override
  void registerUiTools() {}

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json'},
);

Map<String, dynamic> _connection(
  String id,
  String label, {
  String authKind = 'bearer',
  String status = 'needs_credential',
  String? logoUrl,
}) => <String, dynamic>{
  'id': id,
  'label': label,
  'provider': 'custom',
  'authKind': authKind,
  'status': status,
  'apiBaseUrl': 'https://api.example.com',
  'allowedHosts': <String>['api.example.com'],
  'toolId': authKind == 'oauth_mcp' ? 'tool-$id' : null,
  'mcpServer': authKind == 'oauth_mcp' ? label : null,
  'website': 'https://example.com',
  'logoUrl': logoUrl,
};

final class _Engine {
  final _FakeSocket socket = _FakeSocket();
  final List<http.Request> requests = <http.Request>[];
  List<Map<String, dynamic>> pending = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> connections = <Map<String, dynamic>>[];
  int submitStatus = 200;
  Map<String, dynamic> submitBody = <String, dynamic>{'status': 'stored'};
  int cancelStatus = 204;

  http.Request last(String method, String suffix) => requests.lastWhere(
    (http.Request r) => r.method == method && r.url.path.endsWith(suffix),
  );

  bool called(String method, String suffix) => requests.any(
    (http.Request r) => r.method == method && r.url.path.endsWith(suffix),
  );

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final String path = request.url.path;
    final String method = request.method;
    if (path.endsWith('/health')) return _json(<String, dynamic>{'status': 'ok'});
    if (path.endsWith('/credentials/pending')) return _json(pending);
    if (path.endsWith('/submit')) return _json(submitBody, submitStatus);
    if (path.endsWith('/cancel')) return http.Response('', cancelStatus);
    if (path.endsWith('/connection-providers')) {
      return _json(<Map<String, dynamic>>[
        <String, dynamic>{
          'key': 'atlassian',
          'name': 'Atlassian (Jira)',
          'description': 'Jira and Confluence',
          'mcpUrl': 'https://mcp.atlassian.com/v2/mcp',
          'apiBaseUrl': null,
          'website': 'https://www.atlassian.com',
          'apiAuth': <String>['basic'],
          'notes': 'The REST API needs your site.',
        },
      ]);
    }
    if (method == 'PUT' && path.endsWith('/secret')) {
      final String id = path.split('/')[path.split('/').length - 2];
      connections = <Map<String, dynamic>>[
        for (final Map<String, dynamic> c in connections)
          if (c['id'] == id) <String, dynamic>{...c, 'status': 'ready'} else c,
      ];
      return _json(connections.firstWhere((Map<String, dynamic> c) => c['id'] == id));
    }
    if (method == 'POST' && path.endsWith('/sign-in')) {
      return _json(<String, dynamic>{
        'authId': 'auth-1',
        'url': 'https://idp.example/authorize?x=1',
        'status': 'pending',
      }, 202);
    }
    if (method == 'DELETE' && path.contains('/connections/')) {
      return http.Response('', 204);
    }
    if (method == 'PUT' && path.endsWith('/enabled')) {
      final String id = path.split('/')[path.split('/').length - 2];
      final bool enabled =
          (jsonDecode(request.body) as Map<String, dynamic>)['enabled'] as bool;
      connections = <Map<String, dynamic>>[
        for (final Map<String, dynamic> c in connections)
          if (c['id'] == id)
            <String, dynamic>{...c, 'status': enabled ? 'ready' : 'disabled'}
          else
            c,
      ];
      return _json(connections.firstWhere((Map<String, dynamic> c) => c['id'] == id));
    }
    if (path.endsWith('/connections')) {
      if (method == 'GET') return _json(connections);
      final Map<String, dynamic> body =
          jsonDecode(request.body) as Map<String, dynamic>;
      final Map<String, dynamic> created = _connection(
        'new-1',
        body['label'] as String,
        authKind: body['authKind'] as String,
      );
      connections.add(created);
      return _json(created, 201);
    }
    return _json(<dynamic>[]);
  }

  EngineRepository repository() => EngineRepository(
    rest: RestEngineClient(
      baseUri: Uri.parse('http://127.0.0.1:50506/api/v1/'),
      token: 't',
      client: MockClient(handle),
    ),
    socket: socket,
  );

  void emit(String type, String? id, Map<String, dynamic> data) =>
      socket.controller.add(WireFrame(type: type, id: id, data: data));

  void emitRequest({
    String requestId = 'r1',
    String name = 'GitHub',
    String authKind = 'bearer',
    bool needsUsername = false,
    int expiresIn = 600,
  }) => emit('credential.request', 'turn-1', <String, dynamic>{
    'request_id': requestId,
    'connection_id': 'c1',
    'connection_name': name,
    'auth_kind': authKind,
    'needs_username': needsUsername,
    'website': 'https://github.com',
    'logo_url': null,
    'expires_in': expiresIn,
  });
}

Future<DashboardController> _connected(_Engine engine) async {
  final DashboardController controller = DashboardController(
    ({Uri? explicitEndpoint, String? explicitToken}) async =>
        engine.repository(),
  );
  await controller.load();
  await Future<void>.delayed(const Duration(milliseconds: 20));
  expect(controller.isConnected, isTrue);
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  group('credential prompts in DashboardController', () {
    test('a credential.request frame becomes pendingCredential, resolved clears it', () async {
      final _Engine engine = _Engine();
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);

      engine.emitRequest(needsUsername: true, authKind: 'basic');
      final CredentialRequest? request = controller.pendingCredential;
      expect(request?.requestId, 'r1');
      expect(request?.connectionName, 'GitHub');
      expect(request?.needsUsername, isTrue);
      expect(request?.secretLabel, 'Password or token');
      expect(controller.chatPanelVisible, isTrue);

      engine.emitRequest(requestId: 'r2', name: 'Jira');
      engine.emitRequest(); // a repeat of r1 changes nothing
      expect(controller.pendingCredential?.requestId, 'r1');

      engine.emit('credential.resolved', 'turn-1', <String, dynamic>{
        'request_id': 'r1',
        'connection_id': 'c1',
        'status': 'stored',
      });
      expect(controller.pendingCredential?.requestId, 'r2', reason: 'queue advances');
      engine.emit('credential.resolved', null, <String, dynamic>{
        'request_id': 'r2',
        'status': 'cancelled',
      });
      expect(controller.pendingCredential, isNull);
    });

    test('a malformed frame and an already expired request are ignored', () async {
      final _Engine engine = _Engine();
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);
      engine.emit('credential.request', 't', <String, dynamic>{'request_id': 'r1'});
      expect(controller.pendingCredential, isNull);
      engine.emitRequest(expiresIn: 0);
      expect(controller.pendingCredential, isNull);
    });

    test('a request that was open before this client connected is restored', () async {
      final _Engine engine = _Engine()
        ..pending = <Map<String, dynamic>>[
          <String, dynamic>{
            'requestId': 'r7',
            'connectionId': 'c7',
            'connectionName': 'Linear',
            'authKind': 'api_key',
            'needsUsername': false,
            'expiresIn': 300,
          },
        ];
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);
      expect(controller.pendingCredential?.requestId, 'r7');
      expect(controller.pendingCredential?.secretLabel, 'API key');
      expect(engine.called('GET', '/credentials/pending'), isTrue);
    });

    test('submitting sends the value to the credentials route only, then closes the form', () async {
      final _Engine engine = _Engine();
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);
      engine.emitRequest(authKind: 'basic', needsUsername: true);

      await controller.submitCredential(_secret, username: 'amy');

      final http.Request sent = engine.last('POST', '/credentials/r1/submit');
      expect(jsonDecode(sent.body), <String, dynamic>{
        'secret': _secret,
        'username': 'amy',
      });
      // The secret was in exactly one request: never a chat, task or message route.
      final List<http.Request> carrying = engine.requests
          .where((http.Request r) => r.body.contains(_secret) || r.url.toString().contains(_secret))
          .toList();
      expect(carrying, hasLength(1));
      expect(carrying.single.url.path, endsWith('/credentials/r1/submit'));
      expect(controller.pendingCredential, isNull);
      expect(controller.credentialError, isNull);
      expect(controller.isSubmittingCredential, isFalse);
    });

    test('a refused value keeps the form and shows the engine reason', () async {
      final _Engine engine = _Engine()
        ..submitStatus = 400
        ..submitBody = <String, dynamic>{'error': 'Enter the value to store.'};
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);
      engine.emitRequest();
      await controller.submitCredential('x');
      expect(controller.pendingCredential?.requestId, 'r1');
      expect(controller.credentialError, 'Enter the value to store.');
      expect(controller.isSubmittingCredential, isFalse);
    });

    test('cancelling tells the engine; an already finished request just closes', () async {
      final _Engine engine = _Engine();
      final DashboardController controller = await _connected(engine);
      addTearDown(controller.dispose);
      engine.emitRequest();
      await controller.cancelCredential();
      expect(engine.called('POST', '/credentials/r1/cancel'), isTrue);
      expect(controller.pendingCredential, isNull);

      engine.cancelStatus = 404;
      engine.emitRequest(requestId: 'r2');
      await controller.cancelCredential();
      expect(controller.pendingCredential, isNull);
    });
  });

  group('credential card', () {
    const CredentialRequest request = CredentialRequest(
      requestId: 'r1',
      connectionId: 'c1',
      connectionName: 'GitHub',
      authKind: 'bearer',
    );

    Widget app({
      CredentialRequest? credential = request,
      void Function(String, String?)? onSubmit,
      VoidCallback? onCancel,
      String? error,
      bool submitting = false,
    }) => MaterialApp(
      // Desktop control sizes: touch platforms grow buttons to 44-48 dp.
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(
        body: EngineChatPanel(
          provider: EngineLlmProvider(),
          isComposerEnabled: false,
          credential: credential,
          onCredentialSubmit: onSubmit ?? (String _, String? __) {},
          onCredentialCancel: onCancel ?? () {},
          credentialError: error,
          isSubmittingCredential: submitting,
        ),
      ),
    );

    final Finder card = find.byKey(const ValueKey<String>('credential-card'));

    testWidgets('explains that the assistant never sees what is typed', (tester) async {
      await tester.pumpWidget(app());
      expect(card, findsOneWidget);
      expect(find.text('Enter the Token for GitHub'), findsOneWidget);
      expect(find.textContaining('Type it here, not in the chat'), findsOneWidget);
      expect(find.textContaining('assistant never sees it'), findsOneWidget);
      // A letter placeholder stands in for a logo that is not available.
      expect(find.byType(AppServiceLogo), findsOneWidget);
      expect(find.text('G'), findsOneWidget);
      final TextField field = tester.widget<TextField>(
        find.descendant(of: card, matching: find.byType(TextField)),
      );
      expect(field.obscureText, isTrue);
    });

    testWidgets('is absent without a request', (tester) async {
      await tester.pumpWidget(app(credential: null));
      expect(card, findsNothing);
    });

    testWidgets('Save sends the value; Cancel and the error are wired', (tester) async {
      final List<(String, String?)> sent = <(String, String?)>[];
      int cancelled = 0;
      await tester.pumpWidget(
        app(
          onSubmit: (String s, String? u) => sent.add((s, u)),
          onCancel: () => cancelled++,
          error: 'That key was refused.',
        ),
      );
      expect(find.text('That key was refused.'), findsOneWidget);
      await tester.enterText(
        find.descendant(of: card, matching: find.byType(TextField)),
        _secret,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('credential-submit')));
      await tester.tap(find.byKey(const ValueKey<String>('credential-cancel')));
      expect(sent, <(String, String?)>[(_secret, null)]);
      expect(cancelled, 1);
    });

    testWidgets('basic authentication asks for a username as well', (tester) async {
      final List<(String, String?)> sent = <(String, String?)>[];
      await tester.pumpWidget(
        app(
          credential: const CredentialRequest(
            requestId: 'r2',
            connectionId: 'c2',
            connectionName: 'Shop',
            authKind: 'basic',
            needsUsername: true,
          ),
          onSubmit: (String s, String? u) => sent.add((s, u)),
        ),
      );
      final Finder fields = find.descendant(of: card, matching: find.byType(TextField));
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), 'amy');
      await tester.enterText(fields.at(1), 'pw');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('credential-submit')));
      expect(sent, <(String, String?)>[('pw', 'amy')]);
    });

    testWidgets('the mobile view shows the card for a pending request', (tester) async {
      useScreen(tester, const Size(360, 800));
      final _Engine engine = _Engine();
      late final DashboardController dashboard;
      await tester.runAsync(() async {
        dashboard = await _connected(engine);
        engine.emitRequest();
      });
      addTearDown(dashboard.dispose);
      final HiveRuntime runtime = HiveRuntime();
      addTearDown(runtime.dispose);
      final AccountController account = AccountController(
        session: runtime,
        clientProvider: () => null,
      );
      addTearDown(account.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MobileDashboardView(controller: dashboard, accountController: account),
        ),
      );
      await tester.pump();
      expect(card, findsOneWidget);
      expect(find.text('Enter the Token for GitHub'), findsOneWidget);
    });
  });

  group('Settings > Connections', () {
    Future<(DashboardSettingsController, _Engine, List<Uri>)> pump(
      WidgetTester tester, {
      List<Map<String, dynamic>> connections = const <Map<String, dynamic>>[],
    }) async {
      tester.view.physicalSize = const Size(1000, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _Engine engine = _Engine()
        ..connections = <Map<String, dynamic>>[...connections];
      final EngineRepository repository = engine.repository();
      final List<Uri> launched = <Uri>[];
      final DashboardSettingsController settings = DashboardSettingsController(
        repositoryProvider: () => repository,
        urlLauncher: (Uri uri) async {
          launched.add(uri);
          return true;
        },
      );
      addTearDown(settings.dispose);
      final DashboardController dashboard = DashboardController(
        ({Uri? explicitEndpoint, String? explicitToken}) async => null,
      );
      addTearDown(dashboard.dispose);
      final HiveRuntime session = HiveRuntime();
      addTearDown(session.dispose);
      final AccountController account = AccountController(
        session: session,
        clientProvider: () => null,
      );
      addTearDown(account.dispose);
      settings.activePage = SettingsPage.connections;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsMainPanel(
              controller: settings,
              dashboardController: dashboard,
              accountController: account,
            ),
          ),
        ),
      );
      await tester.runAsync(settings.loadConnections);
      await tester.pumpAndSettle();
      return (settings, engine, launched);
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    testWidgets('lists accounts with their status and a placeholder logo', (tester) async {
      await pump(
        tester,
        connections: <Map<String, dynamic>>[
          _connection('c1', 'Work Jira', authKind: 'oauth_mcp', status: 'ready'),
          _connection('c2', 'Shop'),
        ],
      );
      expect(find.text('Connections'), findsWidgets);
      expect(find.text('Work Jira'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Credential needed'), findsOneWidget);
      expect(find.byType(AppServiceLogo), findsNWidgets(2));
      expect(find.text('W'), findsOneWidget);
    });

    testWidgets('shows an empty message that points at the chat', (tester) async {
      await pump(tester);
      expect(find.textContaining('ask the assistant to connect it'), findsOneWidget);
    });

    testWidgets('saves a credential through the engine and never shows it again', (tester) async {
      final (DashboardSettingsController settings, _Engine engine, _) = await pump(
        tester,
        connections: <Map<String, dynamic>>[_connection('c2', 'Shop')],
      );
      await tester.tap(find.text('Shop'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-secret')),
        _secret,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('credential-submit')));
      await settle(tester);

      final http.Request put = engine.last('PUT', '/connections/c2/secret');
      expect(jsonDecode(put.body), <String, dynamic>{'secret': _secret});
      expect(settings.connections.single.status, 'ready');
      expect(find.text('Connected'), findsWidgets);
      // The typed value is cleared once saved, and nothing the engine returned contains it.
      final TextField field = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('credential-secret')),
          matching: find.byType(TextField),
        ),
      );
      expect(field.controller!.text, isEmpty);
      expect(find.text(_secret), findsNothing);
    });

    testWidgets('signing in opens the engine-provided page', (tester) async {
      final (DashboardSettingsController _, _Engine engine, List<Uri> launched) =
          await pump(
            tester,
            connections: <Map<String, dynamic>>[
              _connection('c1', 'Work Jira', authKind: 'oauth_mcp', status: 'needs_sign_in'),
            ],
          );
      await tester.tap(find.text('Work Jira'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('connection-sign-in')));
      await settle(tester);
      expect(engine.called('POST', '/connections/c1/sign-in'), isTrue);
      expect(launched.single.toString(), 'https://idp.example/authorize?x=1');
    });

    testWidgets('can be disabled and removed after a confirmation', (tester) async {
      final (DashboardSettingsController settings, _Engine engine, _) = await pump(
        tester,
        connections: <Map<String, dynamic>>[
          _connection('c1', 'Mail', status: 'ready'),
        ],
      );
      await tester.tap(find.text('Mail'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enabled'));
      await settle(tester);
      expect(jsonDecode(engine.last('PUT', '/connections/c1/enabled').body), <String, dynamic>{
        'enabled': false,
      });
      expect(settings.connections.single.isDisabled, isTrue);

      await tester.tap(find.byKey(const ValueKey<String>('connection-remove')));
      await tester.pumpAndSettle();
      expect(find.text('Remove Mail?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await settle(tester);
      expect(engine.called('DELETE', '/connections/c1'), isTrue);
      expect(settings.connections, isEmpty);
    });

    testWidgets('a preset fills in the form and creates a browser sign-in connection', (tester) async {
      final (DashboardSettingsController settings, _Engine engine, List<Uri> launched) =
          await pump(tester);
      await tester.tap(find.text('New connection'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other service'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Atlassian (Jira)').last);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.widgetWithText(AppTextField, 'MCP server address'),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text,
        'https://mcp.atlassian.com/v2/mcp',
      );
      expect(find.text('The REST API needs your site.'), findsOneWidget);
      final Finder label = find.widgetWithText(AppTextField, 'Name');
      expect(
        tester.widget<TextField>(find.descendant(of: label, matching: find.byType(TextField))).controller!.text,
        'Atlassian (Jira)',
      );
      await tester.tap(find.byKey(const ValueKey<String>('connection-create')));
      await settle(tester);

      final Map<String, dynamic> body =
          jsonDecode(engine.last('POST', '/connections').body) as Map<String, dynamic>;
      expect(body['authKind'], 'oauth_mcp');
      expect(body['provider'], 'atlassian');
      expect(body['mcpUrl'], 'https://mcp.atlassian.com/v2/mcp');
      expect(settings.connections.single.label, 'Atlassian (Jira)');
      expect(engine.called('POST', '/connections/new-1/sign-in'), isTrue);
      expect(launched, isNotEmpty);
    });

    testWidgets('a custom API connection stores its credential after it is created', (tester) async {
      final (DashboardSettingsController _, _Engine engine, _) = await pump(tester);
      await tester.tap(find.text('New connection'));
      await tester.pumpAndSettle();
      Future<void> type(String label, String text) async => tester.enterText(
        find.descendant(
          of: find.widgetWithText(AppTextField, label),
          matching: find.byType(TextField),
        ),
        text,
      );
      await type('Name', 'Shop');
      await type('API address', 'https://api.shop.example/v1');
      await type('Credential', _secret);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('connection-create')));
      await settle(tester);

      final Map<String, dynamic> created =
          jsonDecode(engine.last('POST', '/connections').body) as Map<String, dynamic>;
      expect(created['authKind'], 'bearer');
      expect(created['apiBaseUrl'], 'https://api.shop.example/v1');
      expect(created.containsKey('secret'), isFalse, reason: 'the secret is sent separately');
      expect(
        jsonDecode(engine.last('PUT', '/connections/new-1/secret').body),
        <String, dynamic>{'secret': _secret},
      );
    });
  });
}
