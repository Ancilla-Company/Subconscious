import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/account/account_controller.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';
import 'package:unified_app/features/hive/hive_runtime.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';
import 'package:unified_app/features/settings/presentation/settings_main_panel.dart';

Future<EngineRepository?> _noEngine({
  Uri? explicitEndpoint,
  String? explicitToken,
}) async => null;

final class _FakeSocket implements EngineSocket {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpPlugins(
  WidgetTester tester,
  DashboardSettingsController settings,
) async {
  tester.view.physicalSize = const Size(1000, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final DashboardController dashboard = DashboardController(_noEngine);
  addTearDown(dashboard.dispose);
  final HiveRuntime session = HiveRuntime(
    account: ServerAccountClient(
      baseUri: Uri.parse('https://api.test'),
      tokenStore: MemoryRefreshTokenStore(),
      client: MockClient((http.Request _) async => http.Response('{}', 401)),
    ),
  );
  addTearDown(session.dispose);
  final AccountController account = AccountController(
    session: session,
    clientProvider: () => null,
  );
  addTearDown(account.dispose);
  addTearDown(settings.dispose);
  settings.activePage = SettingsPage.plugins;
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
  await tester.runAsync(settings.loadPlugins);
  await tester.pumpAndSettle();
}

Map<String, dynamic> _pluginJson(
  String uuid,
  String pluginId,
  String name, {
  String sourceType = 'zip',
  String? source,
  String? version = '1.0.0',
  bool enabled = true,
  bool valid = true,
  String? error,
  Map<String, String> views = const <String, String>{
    'context': 'context/index.html',
    'main': 'main/index.html',
  },
  Map<String, dynamic> capabilities = const <String, dynamic>{'tools': true},
}) => <String, dynamic>{
  'uuid': uuid,
  'pluginId': pluginId,
  'name': name,
  'sourceType': sourceType,
  'source': source,
  'version': version,
  'description': null,
  'icon': 'icon.svg',
  'views': views,
  'capabilities': capabilities,
  'enabled': enabled,
  'valid': valid,
  'error': error,
};

/// A tiny in-memory stand-in for the engine's /api/v1/plugins routes.
final class _FakeEngine {
  final List<Map<String, dynamic>> plugins = <Map<String, dynamic>>[];
  final List<http.Request> requests = <http.Request>[];
  Map<String, dynamic>? failure;
  int _next = 1;

  http.Request lastWhere(String method, String path) => requests.lastWhere(
    (http.Request r) => r.method == method && r.url.path == path,
  );

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final List<String> parts =
        request.url.path.replaceFirst('/api/v1/', '').split('/');
    if (failure != null && request.method != 'GET') {
      return _json(failure!, 400);
    }
    if (parts.length == 1) {
      if (request.method == 'GET') return _json(plugins, 200);
      final Map<String, dynamic> body =
          jsonDecode(request.body) as Map<String, dynamic>;
      final Map<String, dynamic> created = <String, dynamic>{
        ..._pluginJson(
          'new-$_next',
          'com.example.p$_next',
          'Plugin $_next',
          sourceType: (body['sourceType'] ?? 'zip') as String,
          source: body['source'] as String?,
        ),
        'enabled': body['enabled'] ?? true,
      };
      _next++;
      plugins.add(created);
      return _json(created, 201);
    }
    final String uuid = parts[1];
    final int index = plugins.indexWhere(
      (Map<String, dynamic> item) => item['uuid'] == uuid,
    );
    if (index < 0) return _json(<String, dynamic>{'error': 'missing'}, 404);
    switch (request.method) {
      case 'DELETE':
        plugins.removeAt(index);
        return http.Response('', 204);
      case 'PUT':
        plugins[index] = <String, dynamic>{
          ...plugins[index],
          ...jsonDecode(request.body) as Map<String, dynamic>,
        };
        return _json(plugins[index], 200);
    }
    return _json(plugins[index], 200);
  }

  http.Response _json(Object body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: <String, String>{'content-type': 'application/json'},
  );

  DashboardSettingsController controller() {
    final EngineRepository repository = EngineRepository(
      rest: RestEngineClient(
        baseUri: Uri.parse('http://127.0.0.1:50506/api/v1/'),
        token: 't',
        client: MockClient(handle),
      ),
      socket: _FakeSocket(),
    );
    return DashboardSettingsController(repositoryProvider: () => repository);
  }
}

void main() {
  test('PluginEntry.fromJson parses views and capabilities', () {
    final PluginEntry plugin = PluginEntry.fromJson(
      _pluginJson('p1', 'com.example.email', 'Email'),
    );
    expect(plugin.pluginId, 'com.example.email');
    expect(plugin.version, '1.0.0');
    expect(plugin.hasContextView, isTrue);
    expect(plugin.hasMainView, isTrue);
    expect(plugin.views['main'], 'main/index.html');
    expect(plugin.capabilities['tools'], isTrue);
    expect(plugin.icon, 'icon.svg');
    expect(plugin.valid, isTrue);
  });

  test('PluginRequest.toJson carries only the set fields', () {
    expect(
      const PluginRequest(
        sourceType: 'url',
        source: 'https://x.test/p.zip',
      ).toJson(),
      <String, dynamic>{
        'sourceType': 'url',
        'source': 'https://x.test/p.zip',
        'enabled': true,
      },
    );
    expect(
      const PluginRequest(sourceType: 'zip', sourceBase64: 'AAAA').toJson(),
      <String, dynamic>{
        'sourceType': 'zip',
        'sourceBase64': 'AAAA',
        'enabled': true,
      },
    );
  });

  test('openSettingsPage(plugins) loads the plugins', () async {
    final _FakeEngine engine = _FakeEngine()
      ..plugins.add(_pluginJson('p1', 'com.example.email', 'Email'));
    final DashboardSettingsController settings = engine.controller();
    addTearDown(settings.dispose);
    settings.openSettingsPage(SettingsPage.plugins);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(settings.plugins.single.name, 'Email');
    expect(settings.isLoadingPlugins, isFalse);
  });

  test('savePlugin installs, updates and deletePlugin removes', () async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    addTearDown(settings.dispose);
    await settings.loadPlugins();

    expect(
      await settings.savePlugin(
        request: const PluginRequest(
          sourceType: 'url',
          source: 'https://x.test/p.zip',
        ),
      ),
      isTrue,
    );
    expect(jsonDecode(engine.lastWhere('POST', '/api/v1/plugins').body), {
      'sourceType': 'url',
      'source': 'https://x.test/p.zip',
      'enabled': true,
    });
    expect(settings.plugins, hasLength(1));
    final PluginEntry created = settings.plugins.single;

    // Update: disable the plugin.
    expect(
      await settings.savePlugin(
        existing: created,
        request: const PluginRequest(sourceType: 'url', enabled: false),
      ),
      isTrue,
    );
    expect(settings.plugins.single.enabled, isFalse);

    expect(await settings.deletePlugin(created), isTrue);
    expect(settings.plugins, isEmpty);
  });

  test('savePlugin surfaces engine rejection', () async {
    final _FakeEngine engine = _FakeEngine()
      ..failure = <String, dynamic>{
        'error': "A plugin with id 'com.example.email' is already installed.",
      };
    final DashboardSettingsController settings = engine.controller();
    addTearDown(settings.dispose);
    await settings.loadPlugins();
    expect(
      await settings.savePlugin(
        request: const PluginRequest(
          sourceType: 'zip',
          sourceBase64: 'AAAA',
        ),
      ),
      isFalse,
    );
    expect(settings.pluginsError, isNotNull);
    expect(settings.plugins, isEmpty);
  });

  testWidgets('plugins page shows the empty state', (WidgetTester tester) async {
    await _pumpPlugins(tester, _FakeEngine().controller());
    expect(
      find.text('No plugins yet. Install one from a folder, a zip, or a link.'),
      findsOneWidget,
    );
  });

  testWidgets('plugins page lists installed plugins', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..plugins.add(_pluginJson('p1', 'com.example.email', 'Email'));
    await _pumpPlugins(tester, engine.controller());
    expect(find.text('Email'), findsOneWidget);
    expect(find.textContaining('Zip · v1.0.0'), findsOneWidget);
  });

  testWidgets('installing from a URL posts the expected JSON', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    await _pumpPlugins(tester, engine.controller());

    await tester.tap(find.text('Install plugin'));
    await tester.pumpAndSettle();

    // Open the "Install from" dropdown (showing 'Folder') and choose the URL.
    await tester.tap(find.text('Folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zip link (URL)').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'https://example.com/plugin.zip'),
      'https://x.test/p.zip',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Install'));
    await tester.pumpAndSettle();

    expect(jsonDecode(engine.lastWhere('POST', '/api/v1/plugins').body), {
      'sourceType': 'url',
      'source': 'https://x.test/p.zip',
      'enabled': true,
    });
  });

  testWidgets('a non-https link is rejected before any request', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    await _pumpPlugins(tester, engine.controller());

    await tester.tap(find.text('Install plugin'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Zip link (URL)').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'https://example.com/plugin.zip'),
      'http://insecure.test/p.zip',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Install'));
    await tester.pumpAndSettle();

    expect(find.text('The link must start with https://'), findsOneWidget);
    expect(
      engine.requests.where((http.Request r) => r.method == 'POST'),
      isEmpty,
    );
  });
}
