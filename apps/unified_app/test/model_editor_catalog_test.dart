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

Map<String, dynamic> _provider(
  String slug,
  String name, {
  String apiType = 'openai',
  String kind = 'first_party',
  String? baseUrl,
  bool inCatalog = true,
  int modelCount = 2,
  List<String> aliases = const <String>[],
}) => <String, dynamic>{
  'slug': slug,
  'displayName': name,
  'aliases': aliases,
  'kind': kind,
  'apiType': apiType,
  'baseUrl': baseUrl,
  'requiresKey': true,
  'modelCount': modelCount,
  'inCatalog': inCatalog,
};

final Map<String, dynamic> _customEntry = <String, dynamic>{
  'slug': 'custom',
  'displayName': 'Custom',
  'aliases': <String>['openai-compatible'],
  'kind': 'custom',
  'apiType': null,
  'baseUrl': null,
  'requiresKey': true,
  'modelCount': 0,
  'inCatalog': false,
};

/// An in-memory stand-in for the engine's model and catalogue routes.
final class _FakeEngine {
  _FakeEngine({
    this.catalogAvailable = true,
    List<Map<String, dynamic>> configurations = const <Map<String, dynamic>>[],
  }) : configs = <Map<String, dynamic>>[...configurations];

  final bool catalogAvailable;
  final List<Map<String, dynamic>> configs;
  final List<http.Request> requests = <http.Request>[];
  Map<String, dynamic>? probeFailure;

  http.Request? last(String method, String path) {
    for (final http.Request request in requests.reversed) {
      if (request.method == method && request.url.path == path) return request;
    }
    return null;
  }

  Map<String, dynamic> bodyOf(http.Request request) =>
      jsonDecode(request.body) as Map<String, dynamic>;

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final String path = request.url.path.replaceFirst('/api/v1/', '');
    switch ((request.method, path)) {
      case ('GET', 'catalog/providers'):
        return _json(<String, dynamic>{
          'version': 'v1',
          'catalogAvailable': catalogAvailable,
          'providers': <Map<String, dynamic>>[
            _provider(
              'openai',
              'OpenAI',
              inCatalog: catalogAvailable,
              modelCount: catalogAvailable ? 2 : 0,
            ),
            _provider(
              'anthropic',
              'Anthropic',
              apiType: 'anthropic',
              inCatalog: catalogAvailable,
              modelCount: catalogAvailable ? 1 : 0,
            ),
            _provider(
              'ollama',
              'Ollama',
              kind: 'local',
              baseUrl: 'http://localhost:11434/v1',
              inCatalog: false,
              modelCount: 0,
            ),
            _customEntry,
          ],
        });
      case ('GET', 'catalog/providers/openai/models'):
        return _json(<String, dynamic>{
          'total': 2,
          'models': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'gpt-4.1',
              'displayName': 'GPT-4.1',
              'inputModes': <String>['text', 'image', 'document'],
              'contextWindow': 128000,
            },
            <String, dynamic>{
              'id': 'gpt-4o-mini',
              'displayName': 'GPT-4o mini',
              'inputModes': <String>['text', 'image'],
              'contextWindow': 1000000,
            },
          ],
        });
      case ('POST', 'catalog/probe'):
        if (probeFailure != null) return _json(probeFailure!, 502);
        return _json(<String, dynamic>{
          'source': 'endpoint',
          'total': 1,
          'models': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'my-private-model', 'matched': false},
          ],
        });
      case ('GET', 'model-configurations'):
        return _json(configs);
      case ('POST', 'model-configurations'):
        final Map<String, dynamic> created = <String, dynamic>{
          'id': 'new-1',
          'hasApiKey': false,
          ...bodyOf(request),
        };
        configs.add(created);
        return _json(created, 201);
      case ('PUT', _) when path.startsWith('model-configurations/'):
        final String id = path.split('/').last;
        final int index = configs.indexWhere(
          (Map<String, dynamic> item) => item['id'] == id,
        );
        configs[index] = <String, dynamic>{
          ...configs[index],
          ...bodyOf(request),
        };
        return _json(configs[index]);
    }
    return _json(<String, dynamic>{'error': 'unexpected $path'}, 404);
  }

  http.Response _json(Object body, [int status = 200]) => http.Response(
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

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

Future<DashboardSettingsController> _openModels(
  WidgetTester tester,
  _FakeEngine engine,
) async {
  tester.view.physicalSize = const Size(1000, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final DashboardSettingsController settings = engine.controller();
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
  settings.activePage = SettingsPage.models;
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
  await tester.runAsync(settings.loadModelConfigurations);
  await tester.pumpAndSettle();
  return settings;
}

Future<void> _openNewEditor(WidgetTester tester) async {
  await tester.tap(find.text('New configuration'));
  await _settle(tester);
}

void main() {
  testWidgets('a catalogue provider offers a model list; picking fills the '
      'model, its context window and what it reads', (tester) async {
    final _FakeEngine engine = _FakeEngine();
    await _openModels(tester, engine);
    await _openNewEditor(tester);

    expect(find.byTooltip('Browse models'), findsOneWidget);
    await tester.tap(find.byTooltip('Browse models'));
    await _settle(tester);

    expect(find.text('Models from OpenAI'), findsOneWidget);
    expect(find.text('GPT-4.1'), findsOneWidget);
    expect(find.textContaining('128K context'), findsOneWidget);
    expect(find.textContaining('1M context'), findsOneWidget);

    await tester.tap(find.text('GPT-4.1'));
    await _settle(tester);

    expect(find.text('gpt-4.1'), findsWidgets);
    expect(find.text('128000'), findsOneWidget);
    expect(find.text('Reads'), findsOneWidget);
    // What the model reads is shown as icons named by a tooltip, not as text.
    expect(find.text('Images'), findsNothing);
    expect(find.byTooltip('Images'), findsWidgets);
    expect(find.byTooltip('Documents'), findsWidgets);
    expect(find.byTooltip('Audio'), findsNothing);

    await tester.tap(find.text('Save'));
    await _settle(tester);
    final Map<String, dynamic> body = engine.bodyOf(
      engine.last('POST', '/api/v1/model-configurations')!,
    );
    expect(body['provider'], 'OpenAI');
    expect(body['model'], 'gpt-4.1');
    expect(body['contextWindow'], 128000);
    expect(body, isNot(contains('apiType')));
  });

  testWidgets('a context window the user already typed is not overwritten', (
    tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    await _openModels(tester, engine);
    await _openNewEditor(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Optional token limit'),
      '9999',
    );
    await tester.tap(find.byTooltip('Browse models'));
    await _settle(tester);
    await tester.tap(find.text('GPT-4.1'));
    await _settle(tester);
    expect(find.text('9999'), findsOneWidget);
    expect(find.text('128000'), findsNothing);
  });

  testWidgets('a custom endpoint chooses its API type, needs a base URL, and '
      'fetches the models its own server lists', (tester) async {
    final _FakeEngine engine = _FakeEngine(
      configurations: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'gw',
          'provider': 'My gateway',
          'model': 'old-model',
          'apiType': 'anthropic',
          'hasApiKey': true,
        },
      ],
    );
    await _openModels(tester, engine);
    await tester.tap(find.text('My gateway · old-model'));
    await _settle(tester);

    // The saved API type is shown, and with no base URL there is nothing to fetch.
    expect(find.text('API type'), findsOneWidget);
    expect(find.text('Anthropic compatible'), findsOneWidget);
    expect(find.byTooltip('Fetch models from the endpoint'), findsNothing);

    // A custom endpoint cannot be saved without a base URL.
    await tester.tap(find.text('Save'));
    await _settle(tester);
    expect(find.text('A custom endpoint needs a base URL.'), findsOneWidget);
    expect(engine.last('PUT', '/api/v1/model-configurations/gw'), isNull);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'https://host/v1 (required)'),
      'ftp://nope',
    );
    await tester.tap(find.text('Save'));
    await _settle(tester);
    expect(
      find.text('The base URL must start with http:// or https://.'),
      findsOneWidget,
    );

    await tester.enterText(
      find.widgetWithText(TextFormField, 'ftp://nope'),
      'https://gateway.example/anthropic',
    );
    await _settle(tester);
    expect(find.byTooltip('Fetch models from the endpoint'), findsOneWidget);
    await tester.tap(find.byTooltip('Fetch models from the endpoint'));
    await _settle(tester);

    final Map<String, dynamic> probe = engine.bodyOf(
      engine.last('POST', '/api/v1/catalog/probe')!,
    );
    expect(probe['apiType'], 'anthropic');
    expect(probe['baseUrl'], 'https://gateway.example/anthropic');
    expect(probe['modelConfigId'], 'gw'); // reuses the stored key
    expect(probe, isNot(contains('apiKey')));

    expect(find.text('Models from your endpoint'), findsOneWidget);
    expect(find.textContaining('Not in the catalogue'), findsOneWidget);
    await tester.tap(find.text('my-private-model'));
    await _settle(tester);
    expect(
      find.textContaining('only text is assumed'),
      findsOneWidget,
      reason: 'a model the catalogue does not know is assumed text-only',
    );

    await tester.tap(find.text('Save'));
    await _settle(tester);
    final Map<String, dynamic> saved = engine.bodyOf(
      engine.last('PUT', '/api/v1/model-configurations/gw')!,
    );
    expect(saved['apiType'], 'anthropic');
    expect(saved['model'], 'my-private-model');
    expect(saved['baseUrl'], 'https://gateway.example/anthropic');
  });

  testWidgets('a typed API key is sent to the probe, and an endpoint error is '
      'shown in the form', (tester) async {
    final _FakeEngine engine = _FakeEngine()
      ..probeFailure = <String, dynamic>{
        'error': 'The endpoint rejected the API key.',
      };
    await _openModels(tester, engine);
    await _openNewEditor(tester);

    // A new custom configuration: pick "Custom", give a URL and a key.
    await tester.tap(find.text('OpenAI').last);
    await _settle(tester);
    await tester.tap(find.text('Custom').last);
    await _settle(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'https://host/v1 (required)'),
      'https://endpoint.example/v1',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Stored encrypted by the engine.'),
      'typed-key',
    );
    await _settle(tester);
    await tester.tap(find.byTooltip('Fetch models from the endpoint'));
    await _settle(tester);

    final Map<String, dynamic> probe = engine.bodyOf(
      engine.last('POST', '/api/v1/catalog/probe')!,
    );
    expect(probe['apiKey'], 'typed-key');
    expect(probe['apiType'], 'openai');
    expect(probe, isNot(contains('modelConfigId'))); // nothing saved yet
    expect(find.text('The endpoint rejected the API key.'), findsOneWidget);
    expect(find.text('Models from your endpoint'), findsNothing);
  });

  testWidgets('a normal provider never keeps a stale API type', (tester) async {
    final _FakeEngine engine = _FakeEngine(
      configurations: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'oa',
          'provider': 'OpenAI',
          'model': 'gpt-4.1',
          'apiType':
              'anthropic', // left over from when it was a custom endpoint
          'hasApiKey': true,
        },
      ],
    );
    await _openModels(tester, engine);
    await tester.tap(find.text('OpenAI · gpt-4.1'));
    await _settle(tester);
    expect(find.text('API type'), findsNothing);
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final Map<String, dynamic> saved = engine.bodyOf(
      engine.last('PUT', '/api/v1/model-configurations/oa')!,
    );
    expect(
      saved['apiType'],
      '',
      reason: 'an empty value clears the stored type',
    );
  });

  testWidgets('an existing configuration whose provider the list does not know '
      'opens as a custom endpoint and keeps its provider name', (tester) async {
    final _FakeEngine engine = _FakeEngine(
      configurations: <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'x',
          'provider': 'Some Gateway',
          'model': 'm',
          'baseUrl': 'https://gw.example/v1',
          'hasApiKey': false,
        },
      ],
    );
    await _openModels(tester, engine);
    await tester.tap(find.text('Some Gateway · m'));
    await _settle(tester);
    expect(find.text('API type'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final Map<String, dynamic> saved = engine.bodyOf(
      engine.last('PUT', '/api/v1/model-configurations/x')!,
    );
    expect(saved['provider'], 'Some Gateway');
    expect(saved['apiType'], 'openai');
  });

  testWidgets('when the catalogue is offline the editor still works and the '
      'model is typed by hand', (tester) async {
    final _FakeEngine engine = _FakeEngine(catalogAvailable: false);
    await _openModels(tester, engine);
    await _openNewEditor(tester);

    expect(find.byTooltip('Browse models'), findsNothing);
    expect(find.byTooltip('Fetch models from the endpoint'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Model name'),
      'gpt-5',
    );
    await tester.tap(find.text('Save'));
    await _settle(tester);
    final Map<String, dynamic> body = engine.bodyOf(
      engine.last('POST', '/api/v1/model-configurations')!,
    );
    expect(body['model'], 'gpt-5');
    expect(body['provider'], 'OpenAI');
  });

  testWidgets(
    'the editor lists the new input choices and keeps text implicit',
    (tester) async {
      await _openModels(tester, _FakeEngine());
      await _openNewEditor(tester);
      // The capability fields are tucked away under "Advanced", so most users
      // never see them. They are not in the tree until the section opens.
      expect(find.text('Accepts images'), findsNothing);
      expect(find.textContaining('Text is always supported'), findsNothing);

      await tester.tap(find.text('Advanced'));
      await _settle(tester);

      for (final String label in <String>[
        'Accepts images',
        'Accepts audio',
        'Accepts video',
        'Accepts documents',
        'Chat model',
        'Speech to text (dictation)',
        'Realtime voice',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('Accepts text'), findsNothing);
      expect(find.textContaining('Text is always supported'), findsOneWidget);
    },
  );
}
