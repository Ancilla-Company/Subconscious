import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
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

Map<String, dynamic> _model(
  String id,
  String name,
  int size, {
  String state = 'notInstalled',
  double progress = 0,
  String? error,
  bool custom = false,
}) => <String, dynamic>{
  'id': id,
  'name': name,
  'description': 'About $name.',
  'languages': <String>['en'],
  'sizeBytes': size,
  'custom': custom,
  'state': state,
  'progress': progress,
  'error': error,
};

/// A stand-in for the engine's /api/v1/audio/local routes.
final class _FakeEngine {
  String? selectedId;
  final String directory = r'C:\Data\models\speech';
  final Map<String, Map<String, dynamic>> models =
      <String, Map<String, dynamic>>{
        'moonshine-tiny-en': _model(
          'moonshine-tiny-en',
          'Moonshine Tiny (English)',
          29858559,
        ),
        'parakeet-110m-en': _model(
          'parakeet-110m-en',
          'Parakeet 110M (English)',
          104337827,
        ),
        'whisper-tiny-en': _model(
          'whisper-tiny-en',
          'Whisper Tiny (English)',
          118071777,
        ),
      };
  final List<http.Request> requests = <http.Request>[];

  void set(
    String id, {
    required String state,
    double progress = 0,
    String? error,
  }) {
    models[id] = <String, dynamic>{
      ...models[id]!,
      'state': state,
      'progress': progress,
      'error': error,
    };
  }

  /// A model the user dropped into the folder by hand.
  void addCustom(String id, String name) {
    models[id] = _model(
      id,
      name,
      52428800,
      state: 'ready',
      progress: 1,
      custom: true,
    );
  }

  Iterable<http.Request> requestsOf(String method) =>
      requests.where((http.Request r) => r.method == method);

  Map<String, dynamic> get snapshot => <String, dynamic>{
    'available': true,
    'selectedId': selectedId,
    'directory': directory,
    'models': models.values.toList(),
  };

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final String path = request.url.path.replaceFirst('/api/v1/', '');
    if (path == 'audio/local' && request.method == 'GET') {
      return _json(snapshot, 200);
    }
    if (path == 'audio/local' && request.method == 'PUT') {
      // Choosing a model never downloads it.
      selectedId =
          (jsonDecode(request.body) as Map<String, dynamic>)['selectedId']
              as String?;
      return _json(snapshot, 200);
    }
    if (path.startsWith('audio/local/') && path.endsWith('/download')) {
      final String id = path.substring(
        'audio/local/'.length,
        path.length - '/download'.length,
      );
      if (models[id]!['state'] != 'ready') {
        set(id, state: 'downloading', progress: 0.4);
      }
      return _json(snapshot, 200);
    }
    if (path.startsWith('audio/local/') && request.method == 'DELETE') {
      final String id = path.substring('audio/local/'.length);
      set(id, state: 'notInstalled');
      return _json(snapshot, 200);
    }
    return _json(<String, dynamic>{'error': 'unexpected $path'}, 404);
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

Future<void> _pump(
  WidgetTester tester,
  DashboardSettingsController settings, {
  SettingsPage page = SettingsPage.models,
  bool audioTab = true,
}) async {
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
  settings.activePage = page;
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
  await tester.runAsync(settings.loadLocalSpeech);
  await tester.pumpAndSettle();
  if (page == SettingsPage.models && audioTab) {
    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
  }
}

/// Lets a tap's request reach the fake engine and the page repaint.
Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

/// Unmounts the panel and stops the controller's download polling before the
/// framework checks for pending timers.
Future<void> _close(
  WidgetTester tester,
  DashboardSettingsController settings,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  settings.dispose();
}

void main() {
  test('LocalSpeechState.fromJson reads models, the choice and busy state', () {
    final LocalSpeechState state = LocalSpeechState.fromJson(<String, dynamic>{
      'available': true,
      'selectedId': 'a',
      'directory': r'C:\models',
      'models': <Map<String, dynamic>>[
        _model('a', 'A', 10, state: 'downloading', progress: 0.5),
        _model('b', 'B', 20, state: 'ready', progress: 1, custom: true),
        _model('c', 'C', 30, state: 'error', error: 'No network'),
      ],
    });
    expect(state.selected!.name, 'A');
    expect(state.selected!.progress, 0.5);
    expect(state.directory, r'C:\models');
    expect(state.isBusy, isTrue);
    expect(state.models[1].isReady, isTrue);
    expect(state.models[1].isCustom, isTrue);
    expect(state.models[0].isCustom, isFalse);
    expect(state.models[2].state, LocalSpeechModelState.error);
    expect(state.models[2].error, 'No network');
    expect(LocalSpeechState.fromJson(<String, dynamic>{}).available, isFalse);
  });

  test('openSettingsPage(models) loads the speech models', () async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    addTearDown(settings.dispose);
    settings.openSettingsPage(SettingsPage.models);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(settings.localSpeech!.models, hasLength(3));
    expect(settings.localSpeech!.selected, isNull);
    expect(settings.localSpeechError, isNull);
  });

  test(
    'choosing a model does not download it; downloading is its own step',
    () async {
      final _FakeEngine engine = _FakeEngine();
      final DashboardSettingsController settings = engine.controller();
      addTearDown(settings.dispose);
      await settings.loadLocalSpeech();

      await settings.selectLocalSpeech('moonshine-tiny-en');
      expect(
        jsonDecode(engine.requestsOf('PUT').single.body),
        <String, dynamic>{'selectedId': 'moonshine-tiny-en'},
      );
      expect(engine.requestsOf('POST'), isEmpty);
      expect(
        settings.localSpeech!.selected!.state,
        LocalSpeechModelState.notInstalled,
      );

      await settings.downloadLocalSpeech('moonshine-tiny-en');
      expect(
        engine.requestsOf('POST').single.url.path,
        '/api/v1/audio/local/moonshine-tiny-en/download',
      );
      expect(
        settings.localSpeech!.selected!.state,
        LocalSpeechModelState.downloading,
      );
      expect(settings.localSpeech!.isBusy, isTrue);

      // A later read sees the finished download.
      engine.set('moonshine-tiny-en', state: 'ready', progress: 1);
      await settings.loadLocalSpeech(silent: true);
      expect(settings.localSpeech!.selected!.isReady, isTrue);
      expect(settings.localSpeech!.isBusy, isFalse);

      await settings.removeLocalSpeech('moonshine-tiny-en');
      expect(
        engine.requests.last.url.path,
        '/api/v1/audio/local/moonshine-tiny-en',
      );
      // Its files are gone but it is still the chosen model, so it can be fetched again.
      expect(
        settings.localSpeech!.selected!.state,
        LocalSpeechModelState.notInstalled,
      );
    },
  );

  test('a failing engine is reported without losing what was loaded', () async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    addTearDown(settings.dispose);
    await settings.loadLocalSpeech();
    final DashboardSettingsController broken = DashboardSettingsController(
      repositoryProvider: () => null,
    );
    addTearDown(broken.dispose);
    await broken.selectLocalSpeech('whisper-tiny-en');
    expect(broken.localSpeechError, isNotNull);
    expect(settings.localSpeech!.models, hasLength(3));
  });

  /// The download button beside the dropdown.
  AppIconButton downloadButton(WidgetTester tester) =>
      tester.widget<AppIconButton>(find.byType(AppIconButton));

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await _settle(tester);
  }

  testWidgets('the Models page has General and Audio tabs, General first', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings, audioTab: false);

    expect(find.text('General'), findsOneWidget);
    expect(find.text('Audio'), findsOneWidget);
    // General holds the model configurations (chat models and the like).
    expect(find.text('New configuration'), findsOneWidget);
    expect(find.text('Dictation model'), findsNothing);

    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(find.text('Dictation model'), findsOneWidget);
    expect(find.text('New configuration'), findsNothing);

    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    expect(find.text('New configuration'), findsOneWidget);
    expect(find.text('Dictation model'), findsNothing);
    await _close(tester, settings);
  });

  testWidgets('General Settings no longer has an Audio section', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings, page: SettingsPage.general);

    expect(find.text('Dictation model'), findsNothing);
    expect(find.text('Audio'), findsNothing);
    await _close(tester, settings);
  });

  testWidgets('the Audio tab offers the three models, off by default', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    expect(find.text('Dictation model'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    expect(find.text('Moonshine Tiny (English) · 28 MB'), findsOneWidget);
    expect(find.text('Parakeet 110M (English) · 100 MB'), findsOneWidget);
    expect(find.text('Whisper Tiny (English) · 113 MB'), findsOneWidget);
    await _close(tester, settings);
  });

  testWidgets('each model shows whether it has been downloaded', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..set('parakeet-110m-en', state: 'ready', progress: 1);
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    // Parakeet is on this machine; the other two are not. "Off" has no icon.
    expect(find.byIcon(FluentIcons.checkmark_circle_20_filled), findsOneWidget);
    expect(
      find.byIcon(FluentIcons.cloud_arrow_down_20_regular),
      findsNWidgets(2),
    );
    Finder labelled(String label) => find.byWidgetPredicate(
      (Widget w) => w is Icon && w.semanticLabel == label,
    );
    expect(labelled('Downloaded'), findsOneWidget);
    expect(labelled('Not downloaded'), findsNWidgets(2));
    await _close(tester, settings);
  });

  testWidgets('the chosen model keeps its icon in the closed dropdown', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..selectedId = 'parakeet-110m-en'
      ..set('parakeet-110m-en', state: 'ready', progress: 1);
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    expect(find.text('Parakeet 110M (English) · 100 MB'), findsOneWidget);
    expect(find.byIcon(FluentIcons.checkmark_circle_20_filled), findsOneWidget);
    expect(find.byIcon(FluentIcons.cloud_arrow_down_20_regular), findsNothing);
    await _close(tester, settings);
  });

  testWidgets('the section says where to put models of your own', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    expect(
      find.textContaining(r'C:\Data\models\speech appear here automatically'),
      findsOneWidget,
    );
    await _close(tester, settings);
  });

  testWidgets(
    'the download button is an outlined icon button beside the field',
    (WidgetTester tester) async {
      final _FakeEngine engine = _FakeEngine();
      final DashboardSettingsController settings = engine.controller();
      await _pump(tester, settings);

      // No text button: the control is an icon button on the dropdown's row.
      expect(find.widgetWithText(FilledButton, 'Download'), findsNothing);
      expect(find.text('Download'), findsNothing);
      final Finder button = find.byTooltip('Download model');
      expect(button, findsOneWidget);
      expect(downloadButton(tester).outlined, isTrue);
      expect(
        downloadButton(tester).icon,
        FluentIcons.arrow_download_20_regular,
      );
      final Rect field = tester.getRect(find.text('Off'));
      final Rect icon = tester.getRect(button);
      expect((icon.center.dy - field.center.dy).abs(), lessThan(16));
      expect(icon.left, greaterThan(field.right));
      // Nothing is chosen, so there is nothing to download.
      expect(downloadButton(tester).onPressed, isNull);
      await _close(tester, settings);
    },
  );

  testWidgets('choosing a model enables the button; pressing it downloads', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    await choose(tester, 'Moonshine Tiny (English) · 28 MB');
    expect(engine.selectedId, 'moonshine-tiny-en');
    expect(engine.requestsOf('POST'), isEmpty);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(downloadButton(tester).onPressed, isNotNull);

    await tester.tap(find.byTooltip('Download model'));
    await _settle(tester);

    expect(engine.requestsOf('POST'), hasLength(1));
    expect(find.text('Downloading 40%'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.4,
    );
    // Nothing more to start while it is downloading.
    expect(downloadButton(tester).onPressed, isNull);
    await _close(tester, settings);
  });

  testWidgets('the progress bar goes away when the download is complete', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..selectedId = 'moonshine-tiny-en'
      ..set('moonshine-tiny-en', state: 'downloading', progress: 0.7);
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    engine.set('moonshine-tiny-en', state: 'ready', progress: 1);
    await tester.runAsync(() => settings.loadLocalSpeech(silent: true));
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('Downloading'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    // And no "Ready" tag or downloaded-models list takes its place.
    expect(find.text('Ready'), findsNothing);
    expect(find.text('Downloaded models'), findsNothing);
    expect(find.byIcon(FluentIcons.delete_20_regular), findsNothing);
    // The dropdown's own icon says it is here, and the button is off.
    expect(find.byIcon(FluentIcons.checkmark_circle_20_filled), findsOneWidget);
    expect(downloadButton(tester).onPressed, isNull);
    await _close(tester, settings);
  });

  testWidgets('a downloaded model has no Ready tag and a disabled button', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..selectedId = 'parakeet-110m-en'
      ..set('parakeet-110m-en', state: 'ready', progress: 1);
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    expect(find.text('Ready'), findsNothing);
    expect(find.text('Downloaded models'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(downloadButton(tester).onPressed, isNull);
    await _close(tester, settings);
  });

  testWidgets('a failed download shows the engine message and can be retried', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..selectedId = 'whisper-tiny-en'
      ..set(
        'whisper-tiny-en',
        state: 'error',
        error: 'The download server returned 503.',
      );
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    expect(find.text('The download server returned 503.'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(downloadButton(tester).onPressed, isNotNull);
    await tester.tap(find.byTooltip('Download model'));
    await _settle(tester);
    expect(find.text('Downloading 40%'), findsOneWidget);
    await _close(tester, settings);
  });

  testWidgets('a model added to the folder is listed with a downloaded icon', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine()
      ..addCustom('custom:whisper-base.en', 'whisper-base.en');
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    expect(find.text('whisper-base.en · 50 MB'), findsOneWidget);
    expect(find.byIcon(FluentIcons.checkmark_circle_20_filled), findsOneWidget);
    await tester.tap(find.text('whisper-base.en · 50 MB').last);
    await _settle(tester);

    expect(engine.selectedId, 'custom:whisper-base.en');
    // Nothing to download: it is already on this machine.
    expect(downloadButton(tester).onPressed, isNull);
    expect(engine.requestsOf('POST'), isEmpty);
    await _close(tester, settings);
  });

  testWidgets('the tabs and the actions share one row', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings, audioTab: false);

    final double tabs = tester.getCenter(find.text('General')).dy;
    expect(
      tester.getCenter(find.text('Reload')).dy,
      moreOrLessEquals(tabs, epsilon: 2),
    );
    expect(
      tester.getCenter(find.text('New configuration')).dy,
      moreOrLessEquals(tabs, epsilon: 2),
    );
    // The actions sit on the right, the tabs on the left.
    expect(
      tester.getCenter(find.text('Reload')).dx,
      greaterThan(tester.getCenter(find.text('Audio')).dx),
    );

    await tester.tap(find.text('Audio'));
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('Reload')).dy,
      moreOrLessEquals(tabs, epsilon: 2),
    );
    expect(find.text('New configuration'), findsNothing);
    await _close(tester, settings);
  });

  testWidgets(
    'Reload on the Audio tab finds a model just added to the folder',
    (WidgetTester tester) async {
      final _FakeEngine engine = _FakeEngine();
      final DashboardSettingsController settings = engine.controller();
      await _pump(tester, settings);
      final int reads = engine.requestsOf('GET').length;

      engine.addCustom('custom:my-model', 'my-model');
      await tester.tap(find.text('Reload'));
      await _settle(tester);

      expect(engine.requestsOf('GET').length, reads + 1);
      expect(engine.requestsOf('GET').last.url.path, '/api/v1/audio/local');
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();
      expect(find.text('my-model · 50 MB'), findsOneWidget);
      await _close(tester, settings);
    },
  );

  testWidgets('a model added later shows up the next time the page loads', (
    WidgetTester tester,
  ) async {
    final _FakeEngine engine = _FakeEngine();
    final DashboardSettingsController settings = engine.controller();
    await _pump(tester, settings);

    engine.addCustom('custom:my-model', 'my-model');
    await tester.runAsync(settings.loadLocalSpeech);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Off'));
    await tester.pumpAndSettle();
    expect(find.text('my-model · 50 MB'), findsOneWidget);
    await _close(tester, settings);
  });
}
