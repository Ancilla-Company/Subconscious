import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/account/account_controller.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';
import 'package:unified_app/features/hive/hive_runtime.dart';
import 'package:unified_app/features/settings/app_theme_set.dart';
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

const String _stored =
    '{"themes":[{"id":"ocean","name":"Ocean","brightness":"dark",'
    '"showBorders":false,"colors":{"primary":"#2255AA","surface":"#0B1622"}},'
    '{"id":"paper","name":"Paper","brightness":"light","colors":{}}]}';

DashboardSettingsController _settings(Map<String, String> general) =>
    DashboardSettingsController(repositoryProvider: () => null)
      ..generalSettings = general
      ..customThemes = AppCustomTheme.listFromSetting(_stored);

AppThemeSet _themes(DashboardSettingsController settings) =>
    appThemeSetFor(settings, accentColor: Colors.black, monochrome: true);

void main() {
  group('custom theme selection', () {
    test('the picker lists built-in themes then custom ones', () {
      final DashboardSettingsController settings = _settings(const {});
      expect(settings.colourThemeOptions, <String>[
        ...DashboardSettingsController.builtInColourThemes,
        'Ocean',
        'Paper',
      ]);
      expect(settings.colourThemeValue, 'Default');
    });

    test('a selected custom theme drives every theme the app uses', () {
      final DashboardSettingsController settings = _settings(const {
        'colour_theme': 'custom:ocean',
        'mode': 'Light',
      });
      expect(settings.activeCustomTheme?.name, 'Ocean');
      expect(settings.colourThemeValue, 'Ocean');
      final AppThemeSet themes = _themes(settings);
      // A custom theme has its own brightness; the lighting mode is ignored.
      expect(themes.themeMode, ThemeMode.dark);
      expect(themes.theme.colorScheme.primary, const Color(0xFF2255AA));
      expect(themes.darkTheme.colorScheme.surface, const Color(0xFF0B1622));
      expect(
        themes.highContrastTheme.colorScheme.surface,
        const Color(0xFF0B1622),
      );
      expect(
        appContrastRatio(
          themes.highContrastTheme.colorScheme.onSurface,
          themes.highContrastTheme.colorScheme.surface,
        ),
        greaterThanOrEqualTo(7),
      );
      // The theme hides borders...
      expect(themes.theme.extension<AppThemeColors>()!.showBorders, isFalse);
      // ...unless the global switch says otherwise.
      settings.generalSettings = <String, String>{
        ...settings.generalSettings,
        DashboardSettingsController.bordersKey: 'Show',
      };
      expect(settings.bordersOverride, isTrue);
      expect(
        _themes(settings).theme.extension<AppThemeColors>()!.showBorders,
        isTrue,
      );
    });

    test('a deleted active theme falls back to the default', () {
      final DashboardSettingsController settings = _settings(const {
        'colour_theme': 'custom:gone',
      });
      expect(settings.activeCustomTheme, isNull);
      expect(settings.accentTheme, AppAccentTheme.neutral);
      expect(settings.colourThemeValue, 'Default');
      final AppThemeSet themes = _themes(settings);
      expect(themes.themeMode, ThemeMode.light);
      expect(themes.theme.extension<AppThemeColors>()!.showBorders, isTrue);
    });

    test(
      'built-in themes get high-contrast variants and the borders switch',
      () {
        final DashboardSettingsController settings = _settings(const {
          'colour_theme': 'Blue',
          'mode': 'Device',
          'borders': 'Hide',
        });
        final AppThemeSet themes = _themes(settings);
        expect(themes.themeMode, ThemeMode.system);
        expect(themes.highContrastDarkTheme.brightness, Brightness.dark);
        expect(themes.highContrastTheme.brightness, Brightness.light);
        expect(themes.theme.extension<AppThemeColors>()!.showBorders, isFalse);
        expect(themes.theme.colorScheme.outlineVariant.a, 0);
        settings.generalSettings = const <String, String>{'borders': 'Theme'};
        expect(settings.bordersOverride, isNull);
      },
    );

    test('custom themes load from the engine-wide setting', () async {
      final EngineRepository repository = EngineRepository(
        rest: RestEngineClient(
          baseUri: Uri.parse('http://127.0.0.1:50506/api/v1/'),
          token: 't',
          client: MockClient((http.Request request) async {
            final bool themes =
                request.url.queryParameters['key'] == 'custom_themes';
            return http.Response(
              themes
                  ? jsonEncode(<Object>[
                      <String, String>{
                        'key': 'custom_themes',
                        'value': _stored,
                      },
                    ])
                  : '[]',
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }),
        ),
        socket: _FakeSocket(),
      );
      final DashboardSettingsController settings = DashboardSettingsController(
        repositoryProvider: () => repository,
      );
      addTearDown(settings.dispose);
      await settings.loadGeneralSettings(force: true);
      expect(settings.customThemes.map((AppCustomTheme t) => t.id), <String>[
        'ocean',
        'paper',
      ]);
    });
  });

  testWidgets('the General settings picker shows and selects custom themes', (
    WidgetTester tester,
  ) async {
    final DashboardController dashboard = DashboardController(_noEngine)
      ..connectionStatus = EngineConnectionStatus.disconnected;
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
    dashboard.settings.customThemes = AppCustomTheme.listFromSetting(_stored);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsMainPanel(
            controller: dashboard.settings,
            dashboardController: dashboard,
            accountController: account,
          ),
        ),
      ),
    );
    final Finder picker = find.byWidgetPredicate(
      (Widget widget) =>
          widget is AppDropdown && widget.label == 'Colour Theme',
    );
    expect(picker, findsOneWidget);
    expect(tester.widget<AppDropdown>(picker).options, contains('Ocean'));

    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: picker, matching: find.text('Default')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ocean').last);
    await tester.pumpAndSettle();

    expect(dashboard.settings.generalSettings['colour_theme'], 'custom:ocean');
    expect(tester.widget<AppDropdown>(picker).value, 'Ocean');
    // Picking a built-in again works as before.
    await dashboard.settings.selectColourTheme('Blue');
    expect(dashboard.settings.generalSettings['colour_theme'], 'Blue');
    expect(dashboard.settings.accentTheme, AppAccentTheme.blue);
  });
}
