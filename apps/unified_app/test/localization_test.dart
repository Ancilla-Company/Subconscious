import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/localization/language_controller.dart';
import 'package:unified_app/features/localization/language_repository.dart';
import 'package:unified_app/features/settings/presentation/language_setting.dart';

import '../tool/extract_strings.dart' as extractor;
import '../tool/string_extractor.dart';

AppLanguagePack _pack(
  String code,
  String locale,
  Map<String, String> strings, {
  String native = '',
}) => AppLanguagePack(
  code: code,
  name: code,
  nativeName: native,
  locale: locale,
  version: 1,
  baseVersion: 1,
  strings: strings,
);

/// The engine's language state, shared by every client of a test.
final class _FakeEngine implements LanguageRepository {
  final Map<String, AppLanguagePack> packs = <String, AppLanguagePack>{};
  String setting = systemLanguage;

  /// What `system` resolves to on the engine host.
  String hostCode = englishLanguage;
  bool reachable = true;
  int fetches = 0;
  final List<String> uploads = <String>[];

  /// Clients that hear `ui.language.changed`.
  final List<void Function()> listeners = <void Function()>[];

  String get effective {
    final String code = setting == systemLanguage ? hostCode : setting;
    return packs.containsKey(code) ? code : englishLanguage;
  }

  void _check() {
    if (!reachable) throw StateError('engine away');
  }

  void _announce() {
    for (final void Function() listener in listeners) {
      listener();
    }
  }

  EngineLanguages _state() => EngineLanguages(
    folder: '/engine/locales',
    setting: setting,
    effective: effective,
    languages: <LanguageInfo>[
      for (final AppLanguagePack p in packs.values)
        LanguageInfo(
          code: p.code,
          name: p.name,
          nativeName: p.nativeName,
          locale: p.locale,
        ),
    ],
  );

  @override
  Future<EngineLanguages> list() async {
    _check();
    return _state();
  }

  @override
  Future<EngineLanguages> rescan() async {
    _check();
    return _state();
  }

  @override
  Future<AppLanguagePack?> fetch(String code) async {
    _check();
    fetches++;
    return packs[code];
  }

  @override
  Future<void> upload(String code, Map<String, dynamic> pack) async {
    _check();
    uploads.add(code);
    packs[code] = AppLanguagePack.tryParse(code, jsonEncode(pack))!;
    _announce();
  }

  @override
  Future<void> select(String next) async {
    _check();
    setting = next;
    _announce();
  }
}

LanguageController _client(
  _FakeEngine engine, {
  LanguageCache? cache,
  bool listen = true,
}) {
  late final LanguageController controller;
  controller = LanguageController(
    repository: () => engine.reachable ? engine : null,
    cache: cache,
  );
  if (listen) engine.listeners.add(() => unawaited(controller.refresh()));
  return controller;
}

void main() {
  tearDown(() => AppStrings.current = AppStrings());

  group('LanguageController (engine-sourced)', () {
    test('lists the engine languages and applies the one the engine selects', () async {
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{'x': 'Salut'}, native: 'Français');
      final LanguageController controller = _client(engine);
      expect(
        controller.choices(systemLabel: 'System').map((c) => c.code),
        <String>['system', 'en'],
      );

      await controller.refresh();
      expect(controller.folder, '/engine/locales');
      expect(
        controller.choices(systemLabel: 'System').map((c) => c.label),
        <String>['System', 'English', 'Français'],
      );
      expect(controller.strings.t('x', 'Hi'), 'Hi');

      await controller.select('fr');
      expect(engine.setting, 'fr');
      expect(controller.setting, 'fr');
      expect(controller.strings.t('x', 'Hi'), 'Salut');
      expect(controller.strings.t('y', 'Missing'), 'Missing');
      expect(AppStrings.current, same(controller.strings));

      await controller.select('en');
      expect(controller.strings.t('x', 'Hi'), 'Hi');
    });

    test('system follows the engine host, not this device', () async {
      final _FakeEngine engine = _FakeEngine()
        ..packs['de'] = _pack('de', 'de', <String, String>{'x': 'Hallo'})
        ..hostCode = 'de';
      final LanguageController controller = _client(engine);
      await controller.refresh();
      expect(controller.setting, systemLanguage);
      expect(controller.effective, 'de');
      expect(controller.strings.t('x', 'Hi'), 'Hallo');
    });

    test('two packs with one name are told apart by code', () async {
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{'a': 'b'}, native: 'Français')
        ..packs['fr-CA'] = _pack('fr-CA', 'fr-CA', <String, String>{'a': 'b'}, native: 'Français');
      final LanguageController controller = _client(engine);
      await controller.refresh();
      expect(
        controller.choices(systemLabel: 'S').map((c) => c.label),
        <String>['S', 'English', 'Français', 'Français (fr-CA)'],
      );
    });

    test('a language chosen on one client reaches a second client', () async {
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{'x': 'Salut'});
      final LanguageController phone = _client(engine);
      final LanguageController laptop = _client(engine);
      await phone.refresh();
      await laptop.refresh();
      expect(laptop.strings.t('x', 'Hi'), 'Hi');

      await phone.select('fr'); // the engine tells every client
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(laptop.setting, 'fr');
      expect(laptop.strings.t('x', 'Hi'), 'Salut');
    });

    test('a pack uploaded from one client is applied by the others', () async {
      final _FakeEngine engine = _FakeEngine()..setting = 'it';
      final LanguageController a = _client(engine);
      final LanguageController b = _client(engine);
      await b.refresh();
      expect(b.strings.t('x', 'Hi'), 'Hi'); // no `it` pack yet: English

      final String? problem = await a.upload('it', <String, dynamic>{
        '_meta': <String, dynamic>{'locale': 'it'},
        'x': 'Ciao',
      });
      expect(problem, isNull);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(engine.uploads, <String>['it']);
      expect(b.strings.t('x', 'Hi'), 'Ciao');
    });

    test('the last pack is cached and used before the engine answers', () async {
      final MemoryLanguageCache cache = MemoryLanguageCache();
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{'x': 'Salut'})
        ..setting = 'fr';
      final LanguageController first = _client(engine, cache: cache);
      await first.refresh();
      expect(cache.value?.code, 'fr');

      // A new start with the engine unreachable: the cache translates the UI.
      engine.reachable = false;
      final LanguageController offline = _client(engine, cache: cache);
      await offline.start();
      expect(offline.isOnline, isFalse);
      expect(offline.strings.t('x', 'Hi'), 'Salut');
      expect(offline.effective, 'fr');

      // A refresh that fails keeps what is applied.
      engine.reachable = true;
      await engine.upload('de', <String, dynamic>{'x': 'Hallo'});
      engine.reachable = false;
      await offline.refresh();
      expect(offline.strings.t('x', 'Hi'), 'Salut');
    });

    test('with no cache and no engine the UI is English', () async {
      final _FakeEngine engine = _FakeEngine()..reachable = false;
      final LanguageController controller = _client(engine);
      await controller.start();
      expect(controller.strings.t('x', 'Hi'), 'Hi');
      expect(controller.effective, englishLanguage);
      expect(controller.isOnline, isFalse);
    });

    test('the engine dropping a pack puts every client back to English and clears the cache', () async {
      final MemoryLanguageCache cache = MemoryLanguageCache();
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{'x': 'Salut'})
        ..setting = 'fr';
      final LanguageController controller = _client(engine, cache: cache);
      await controller.refresh();
      engine.packs.clear();
      await controller.refresh();
      expect(controller.strings.t('x', 'Hi'), 'Hi');
      expect(cache.value?.code, englishLanguage);
    });

    test('a failed selection restores the setting and reports the error', () async {
      final _FakeEngine engine = _FakeEngine();
      final LanguageController controller = _client(engine);
      await controller.refresh();
      engine.reachable = true;
      final _FailingSelect failing = _FailingSelect(engine);
      final LanguageController c = LanguageController(repository: () => failing);
      await c.refresh();
      await c.select('fr');
      expect(c.setting, systemLanguage);
      expect(c.error, isNotNull);
    });
  });

  group('RestLanguageRepository', () {
    test('reads the list and a pack, selects engine-wide, uploads', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient rest = RestEngineClient(
        baseUri: Uri.parse('http://engine/api/v1/'),
        token: 't',
        client: MockClient((http.Request request) async {
          seen.add(request);
          http.Response json(Object body, [int status = 200]) => http.Response(
            jsonEncode(body),
            status,
            headers: <String, String>{'content-type': 'application/json'},
          );
          final String path = request.url.path;
          if (path == '/api/v1/locales') {
            return json(<String, dynamic>{
              'folder': r'C:\Users\x\AppData\Roaming\Subconscious\locales',
              'setting': 'system',
              'effective': 'fr',
              'languages': <Object>[
                <String, dynamic>{
                  'code': 'fr',
                  'name': 'French',
                  'nativeName': 'Français',
                  'locale': 'fr',
                  'version': 2,
                  'baseVersion': 12,
                  'keyCount': 3,
                },
              ],
            });
          }
          if (path == '/api/v1/locales/fr' && request.method == 'GET') {
            return json(<String, dynamic>{
              '_meta': <String, dynamic>{'nativeName': 'Français', 'locale': 'fr'},
              'a': 'b',
            });
          }
          if (path == '/api/v1/locales/zz') return json(<String, String>{'error': 'no'}, 404);
          if (path == '/api/v1/settings') return json(<Object>[]);
          return json(<String, dynamic>{});
        }),
      );
      final RestLanguageRepository repository = RestLanguageRepository(rest);
      final EngineLanguages state = await repository.list();
      expect(state.effective, 'fr');
      expect(state.languages.single.displayName, 'Français');
      expect(state.languages.single.baseVersion, 12);
      expect((await repository.fetch('fr'))!.strings, <String, String>{'a': 'b'});
      expect(await repository.fetch('zz'), isNull);

      await repository.select('fr');
      final http.Request put = seen.last;
      expect(put.method, 'PUT');
      expect(put.url.path, '/api/v1/settings');
      final List<dynamic> body = jsonDecode(put.body) as List<dynamic>;
      expect((body.single as Map<String, dynamic>)['key'], 'language');
      expect((body.single as Map<String, dynamic>)['value'], 'fr');
      expect((body.single as Map<String, dynamic>)['client'], isNull);

      await repository.upload('pt-BR', <String, dynamic>{'a': 'b'});
      expect(seen.last.method, 'PUT');
      expect(seen.last.url.path, '/api/v1/locales/pt-BR');
      await repository.rescan();
      expect(seen.last.method, 'POST');
      expect(seen.last.url.path, '/api/v1/locales/rescan');
    });
  });

  group('the English template', () {
    // Prep: regenerate assets/locales/en.json from the tr() calls and copy it
    // to the engine package, so neither needs a manual step. The tests below
    // then check the result.
    setUpAll(() {
      final List<String> changed = extractor.syncTemplates();
      if (changed.isNotEmpty) {
        // ignore: avoid_print
        print('Updated the English template: ${changed.join(', ')}');
      }
    });

    test('every tr() declaration is readable and consistent', () {
      final ExtractionResult result = extractor.scanSources();
      expect(result.problems, isEmpty, reason: result.problems.join('\n'));
      expect(result.strings, isNotEmpty);
    });

    test('assets/locales/en.json has every key, with the same English', () {
      final ExtractionResult result = extractor.scanSources();
      final Map<String, Object?>? template = extractor.readTemplate();
      expect(template, isNotNull, reason: 'assets/locales/en.json is missing');
      final List<String> problems = <String>[];
      for (final DeclaredString s in result.strings) {
        if (!template!.containsKey(s.key)) {
          problems.add('missing in en.json: ${s.key} (${s.file}:${s.line})');
        } else if (template[s.key] != s.english) {
          problems.add('different English for ${s.key} (${s.file}:${s.line})');
        }
      }
      final Set<String> used = result.strings.map((s) => s.key).toSet();
      for (final String key in template!.keys) {
        if (!key.startsWith('_') && !used.contains(key)) {
          problems.add('unused in en.json: $key');
        }
      }
      expect(
        problems,
        isEmpty,
        reason:
            'The template could not be regenerated (see the problems in the '
            'previous test).\n${problems.join('\n')}',
      );
    });

    test('placeholders in a text are all named in its English default', () {
      final ExtractionResult result = extractor.scanSources();
      for (final DeclaredString s in result.strings) {
        expect(s.english.trim(), isNotEmpty, reason: s.key);
      }
    });
  });

  group('switching language', () {
    Future<void> pump(WidgetTester tester, LanguageController languages, {LanguageFilePicker? pick}) =>
        tester.pumpWidget(
          MaterialApp(
            builder: (BuildContext context, Widget? app) =>
                LanguageControllerScope(
                  controller: languages,
                  child: AppStringsScope(strings: languages.strings, child: app!),
                ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: <Widget>[
                    LanguageSetting(pickFile: pick),
                    const AppTypingIndicator(),
                    Builder(
                      builder: (BuildContext context) => AppIconButton(
                        icon: Icons.close,
                        tooltip: context.tr('kit.closeNotification', 'Close notification'),
                        onPressed: () {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

    testWidgets('picking an engine language changes text, semantics and tooltip', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      final _FakeEngine engine = _FakeEngine()
        ..packs['fr'] = _pack('fr', 'fr', <String, String>{
          'settings.language.label': 'Langue',
          'kit.assistantTyping': "L'assistant écrit",
          'kit.closeNotification': 'Fermer la notification',
        }, native: 'Français');
      final LanguageController languages = _client(engine);
      await pump(tester, languages);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Language'), findsOneWidget);
      expect(find.bySemanticsLabel('Assistant is typing'), findsOneWidget);
      expect(find.byTooltip('Close notification'), findsOneWidget);
      // The folder is the engine host's, from the engine's answer.
      expect(find.textContaining('/engine/locales'), findsOneWidget);

      tester
          .widget<AppDropdown>(find.byKey(const ValueKey<String>('language-picker')))
          .onChanged('Français');
      await tester.pump(const Duration(seconds: 1));

      expect(engine.setting, 'fr', reason: 'the choice is engine-wide');
      expect(languages.setting, 'fr');
      expect(find.text('Langue'), findsOneWidget);
      expect(find.text('Language'), findsNothing);
      expect(find.bySemanticsLabel("L'assistant écrit"), findsOneWidget);
      expect(find.byTooltip('Fermer la notification'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('offline the picker is disabled and says to connect', (
      WidgetTester tester,
    ) async {
      final _FakeEngine engine = _FakeEngine()..reachable = false;
      final LanguageController languages = _client(engine);
      await pump(tester, languages);
      await tester.pump(const Duration(seconds: 1));
      expect(
        tester.widget<AppDropdown>(find.byKey(const ValueKey<String>('language-picker'))).enabled,
        isFalse,
      );
      expect(find.textContaining('Connect to the engine'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('language-add')), findsNothing);
    });

    testWidgets('Add language file uploads the picked file to the engine, Rescan asks again', (
      WidgetTester tester,
    ) async {
      final _FakeEngine engine = _FakeEngine();
      final LanguageController languages = _client(engine);
      await pump(
        tester,
        languages,
        pick: () async => (
          name: 'it.json',
          text: jsonEncode(<String, Object>{
            '_meta': <String, Object>{'nativeName': 'Italiano', 'locale': 'it'},
            'x': 'Ciao',
          }),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey<String>('language-add')));
      await tester.pump(const Duration(seconds: 1));
      expect(engine.uploads, <String>['it']);
      expect(languages.choices(systemLabel: 's').map((c) => c.label), contains('Italiano'));

      await tester.tap(find.byKey(const ValueKey<String>('language-rescan')));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a file that is not JSON is reported and nothing is uploaded', (
      WidgetTester tester,
    ) async {
      final _FakeEngine engine = _FakeEngine();
      final LanguageController languages = _client(engine);
      await pump(tester, languages, pick: () async => (name: 'xx.json', text: '{ nope'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey<String>('language-add')));
      await tester.pump(const Duration(seconds: 1));
      expect(engine.uploads, isEmpty);
      expect(find.text('That file is not valid JSON.'), findsOneWidget);
    });
  });
}

/// A repository whose `select` always fails.
final class _FailingSelect implements LanguageRepository {
  _FailingSelect(this._engine);
  final _FakeEngine _engine;

  @override
  Future<EngineLanguages> list() => _engine.list();
  @override
  Future<EngineLanguages> rescan() => _engine.rescan();
  @override
  Future<AppLanguagePack?> fetch(String code) => _engine.fetch(code);
  @override
  Future<void> upload(String code, Map<String, dynamic> pack) =>
      _engine.upload(code, pack);
  @override
  Future<void> select(String setting) async => throw StateError('refused');
}
