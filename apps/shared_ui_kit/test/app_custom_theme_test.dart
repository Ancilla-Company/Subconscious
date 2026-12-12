import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

void main() {
  group('hex colours', () {
    test('parses #RRGGBB and #AARRGGBB only', () {
      expect(parseAppHexColor('#1a73e8'), const Color(0xFF1A73E8));
      expect(parseAppHexColor(' #801A73E8 '), const Color(0x801A73E8));
      for (final Object? bad in <Object?>[
        '1A73E8',
        '#12345',
        '#GGGGGG',
        'red',
        null,
        12,
      ]) {
        expect(parseAppHexColor(bad), isNull, reason: '$bad');
      }
      expect(appHexColor(const Color(0xFF1A73E8)), '#1A73E8');
      expect(appHexColor(const Color(0x801A73E8)), '#801A73E8');
    });

    test('contrast ratio', () {
      expect(appContrastRatio(Colors.black, Colors.white), closeTo(21, 0.01));
      expect(appReadableOn(const Color(0xFFFFD700)), Colors.black);
      expect(appReadableOn(const Color(0xFF102040)), Colors.white);
    });
  });

  group('AppCustomTheme', () {
    const String stored =
        '{"themes":[{"id":"ocean","name":"Ocean","brightness":"dark",'
        '"showBorders":false,"colors":{"primary":"#2255AA",'
        '"surface":"#0B1622","statusConnected":"#00FF00","bogus":"#000000",'
        '"error":"nope"}},{"name":"no id"},7]}';

    test('reads the stored list and skips what it cannot use', () {
      final List<AppCustomTheme> themes = AppCustomTheme.listFromSetting(
        stored,
      );
      expect(themes, hasLength(1));
      final AppCustomTheme ocean = themes.single;
      expect(ocean.id, 'ocean');
      expect(ocean.name, 'Ocean');
      expect(ocean.brightness, Brightness.dark);
      expect(ocean.showBorders, isFalse);
      expect(ocean.settingValue, 'custom:ocean');
      expect(ocean.colors.keys, <String>[
        'primary',
        'surface',
        'statusConnected',
      ]);
      expect(AppCustomTheme.listFromSetting(null), isEmpty);
      expect(AppCustomTheme.listFromSetting('{'), isEmpty);
      expect(AppCustomTheme.listFromSetting('[]'), isEmpty);
      // Round trip.
      expect(AppCustomTheme.fromJson(ocean.toJson()), ocean);
    });

    test('keeps given colours exactly and derives the rest', () {
      final AppCustomTheme ocean = AppCustomTheme.listFromSetting(stored)
          .single;
      final ColorScheme scheme = ocean.colorScheme();
      expect(scheme.brightness, Brightness.dark);
      expect(scheme.primary, const Color(0xFF2255AA));
      expect(scheme.surface, const Color(0xFF0B1622));
      // Derived text reads on its background.
      expect(
        appContrastRatio(scheme.onPrimary, scheme.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        appContrastRatio(scheme.onSurface, scheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      // Containers follow the given surface, not the seed's palette.
      expect(scheme.surfaceContainer, isNot(scheme.surface));
      expect(
        appContrastRatio(scheme.surfaceContainer, scheme.surface),
        lessThan(1.5),
      );
      expect(ocean.themeColors().statusConnected, const Color(0xFF00FF00));
      expect(ocean.themeColors().statusConnecting, AppColors.statusConnecting);
    });

    test('a light primary gets dark text unless the theme names one', () {
      const AppCustomTheme gold = AppCustomTheme(
        id: 'gold',
        name: 'Gold',
        colors: <String, Color>{'primary': Color(0xFFFFD700)},
      );
      expect(gold.colorScheme().onPrimary, Colors.black);
      const AppCustomTheme given = AppCustomTheme(
        id: 'gold',
        name: 'Gold',
        colors: <String, Color>{
          'primary': Color(0xFFFFD700),
          'onPrimary': Color(0xFFFFFFFF),
        },
      );
      expect(given.colorScheme().onPrimary, Colors.white);
    });

    test('AppTheme.custom carries colours, borders and the extension', () {
      final AppCustomTheme ocean = AppCustomTheme.listFromSetting(stored)
          .single;
      final ThemeData data = AppTheme.custom(ocean);
      expect(data.brightness, Brightness.dark);
      expect(data.extension<AppThemeColors>()!.showBorders, isFalse);
      expect(data.colorScheme.outlineVariant.a, 0);
      // The global switch overrides the theme.
      final ThemeData shown = AppTheme.custom(ocean, showBorders: true);
      expect(shown.extension<AppThemeColors>()!.showBorders, isTrue);
      expect(shown.colorScheme.outlineVariant.a, greaterThan(0));
    });
  });

  group('high contrast', () {
    for (final (String name, ThemeData data) in <(String, ThemeData)>[
      ('light', AppTheme.light(highContrast: true)),
      ('dark', AppTheme.dark(highContrast: true)),
      ('neutral', AppTheme.light(monochrome: true, highContrast: true)),
      (
        'blue dark',
        AppTheme.dark(seedColor: const Color(0xFF0067C0), highContrast: true),
      ),
      (
        'custom',
        AppTheme.custom(
          const AppCustomTheme(
            id: 'x',
            name: 'X',
            colors: <String, Color>{'primary': Color(0xFF7C3AED)},
          ),
          highContrast: true,
        ),
      ),
    ]) {
      test('$name: text at 7:1 on every surface, strong outlines', () {
        final ColorScheme s = data.colorScheme;
        for (final Color surface in <Color>[
          s.surface,
          s.surfaceContainerLowest,
          s.surfaceContainerLow,
          s.surfaceContainer,
          s.surfaceContainerHigh,
          s.surfaceContainerHighest,
        ]) {
          expect(
            appContrastRatio(s.onSurface, surface),
            greaterThanOrEqualTo(7),
          );
          expect(
            appContrastRatio(s.onSurfaceVariant, surface),
            greaterThanOrEqualTo(7),
          );
        }
        // 7:1 where practical: a custom theme's exact primary is kept, so its
        // text is the best black/white can do when 7:1 is out of reach.
        final double best = appContrastRatio(
          appReadableOn(s.primary),
          s.primary,
        );
        expect(
          appContrastRatio(s.onPrimary, s.primary),
          greaterThanOrEqualTo(best < 7 ? best : 7),
        );
        expect(
          appContrastRatio(s.outlineVariant, s.surface),
          greaterThanOrEqualTo(3),
        );
        final ColorScheme normal =
            (name == 'dark' ? AppTheme.dark() : null)?.colorScheme ??
            AppTheme.light().colorScheme;
        expect(
          appContrastRatio(s.outlineVariant, s.surface),
          greaterThan(appContrastRatio(normal.outlineVariant, normal.surface)),
        );
      });
    }

    test('built-in themes are unchanged by default', () {
      final ThemeData data = AppTheme.light();
      expect(data.extension<AppThemeColors>()!.showBorders, isTrue);
      expect(
        data.colorScheme.primary,
        ColorScheme.fromSeed(seedColor: AppColors.seed).primary,
      );
    });
  });

  group('hidden borders', () {
    testWidgets('fields lose their border; AppThemeColors reports it', (
      WidgetTester tester,
    ) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(showBorders: false),
          home: Scaffold(
            body: AppFormTheme(
              child: Builder(
                builder: (BuildContext context) {
                  captured = context;
                  return const AppTextField(hintText: 'x');
                },
              ),
            ),
          ),
        ),
      );
      expect(AppThemeColors.of(captured).showBorders, isFalse);
      final InputBorder? border = Theme.of(captured)
          .inputDecorationTheme
          .enabledBorder;
      expect(border!.borderSide.color.a, 0);
    });

    testWidgets('a panel divider still highlights on hover', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(showBorders: false),
          home: Scaffold(
            body: Row(
              children: <Widget>[
                const Expanded(child: SizedBox()),
                AppPanelDivider(onDragUpdate: (DragUpdateDetails _) {}),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ),
      );
      Color rule() => tester
          .widget<ColoredBox>(
            find.byKey(const ValueKey<String>('app-panel-divider-rule')),
          )
          .color;
      expect(rule().a, 0); // no rule while borders are hidden
      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byType(AppPanelDivider)));
      await tester.pump();
      expect(rule().a, greaterThan(0));
      final Size handle = tester.getSize(
        find.byKey(const ValueKey<String>('app-panel-divider-rule')),
      );
      expect(handle.width, 3);
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(rule().a, 0);
    });
  });
}
