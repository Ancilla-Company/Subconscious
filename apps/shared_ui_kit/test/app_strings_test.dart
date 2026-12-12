import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

void main() {
  tearDown(() => AppStrings.current = AppStrings());

  group('AppLanguagePack.tryParse', () {
    test('toSource round-trips a pack (used to cache the engine language)', () {
      const AppLanguagePack pack = AppLanguagePack(
        code: 'fr',
        name: 'French',
        nativeName: 'Français',
        locale: 'fr-FR',
        version: 3,
        baseVersion: 2,
        strings: <String, String>{'a.b': 'Bonjour {name}'},
      );
      final AppLanguagePack? back = AppLanguagePack.tryParse('fr', pack.toSource());
      expect(back!.strings, pack.strings);
      expect(back.nativeName, 'Français');
      expect(back.locale, 'fr-FR');
      expect(back.version, 3);
      expect(back.baseVersion, 2);
    });

    test('reads meta and string entries', () {
      final AppLanguagePack? pack = AppLanguagePack.tryParse('fr', '''
{
  "_meta": {"name": "French", "nativeName": "Français", "locale": "fr-FR",
            "version": 3, "baseVersion": 2},
  "a.b": "Bonjour {name}",
  "num": 5
}''');
      expect(pack, isNotNull);
      expect(pack!.code, 'fr');
      expect(pack.displayName, 'Français');
      expect(pack.name, 'French');
      expect(pack.locale, 'fr-FR');
      expect(pack.version, 3);
      expect(pack.baseVersion, 2);
      expect(pack.strings, <String, String>{'a.b': 'Bonjour {name}'});
    });

    test('a file without _meta still loads, named by its code', () {
      final AppLanguagePack? pack = AppLanguagePack.tryParse('de', '{"k":"v"}');
      expect(pack!.displayName, 'de');
      expect(pack.locale, 'de');
      expect(pack.baseVersion, isNull);
    });

    test('bad files return null instead of throwing', () {
      expect(AppLanguagePack.tryParse('x', 'not json'), isNull);
      expect(AppLanguagePack.tryParse('x', '[1,2]'), isNull);
      expect(AppLanguagePack.tryParse('x', ''), isNull);
    });
  });

  group('AppStrings', () {
    test('falls back to English per key', () {
      final AppStrings strings = AppStrings()
        ..apply(AppLanguagePack.tryParse('fr', '{"a":"Un","b":""}'));
      expect(strings.t('a', 'One'), 'Un');
      expect(strings.t('missing', 'Two'), 'Two');
      expect(strings.t('b', 'Three'), 'Three', reason: 'empty counts as missing');
      strings.apply(null);
      expect(strings.t('a', 'One'), 'One');
    });

    test('fills placeholders, leaving unknown ones', () {
      final AppStrings strings = AppStrings()
        ..apply(AppLanguagePack.tryParse('fr', '{"k":"{n} sur {total} {x}"}'));
      expect(
        strings.t('k', 'unused', args: <String, Object?>{'n': 2, 'total': 5}),
        '2 sur 5 {x}',
      );
      expect(
        strings.t('other', 'Line {line}', args: <String, Object?>{'line': 7}),
        'Line 7',
      );
    });
  });

  testWidgets('context.tr follows the scope and rebuilds on a change', (
    WidgetTester tester,
  ) async {
    final AppStrings strings = AppStrings();
    await tester.pumpWidget(
      AppStringsScope(
        strings: strings,
        child: Builder(
          builder: (BuildContext context) => Directionality(
            textDirection: TextDirection.ltr,
            child: Text(context.tr('greet', 'Hello')),
          ),
        ),
      ),
    );
    expect(find.text('Hello'), findsOneWidget);
    strings.apply(AppLanguagePack.tryParse('fr', '{"greet":"Bonjour"}'));
    await tester.pump();
    expect(find.text('Bonjour'), findsOneWidget);
  });

  testWidgets('without a scope the English default is used', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) => Directionality(
          textDirection: TextDirection.ltr,
          child: Text(context.tr('greet', 'Hello')),
        ),
      ),
    );
    expect(find.text('Hello'), findsOneWidget);
  });

  testWidgets('AppDropdown shows optionLabels but reports the option', (
    WidgetTester tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppDropdown(
            label: 'Mode',
            value: 'Light',
            options: const <String>['Light', 'Dark'],
            optionLabels: const <String, String>{'Light': 'Clair'},
            onChanged: (String v) => picked = v,
          ),
        ),
      ),
    );
    expect(find.text('Clair'), findsOneWidget);
    await tester.tap(find.text('Clair'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark').last);
    await tester.pumpAndSettle();
    expect(picked, 'Dark');
  });
}
