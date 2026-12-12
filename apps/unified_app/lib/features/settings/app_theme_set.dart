import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'controller/settings_controller.dart';

/// The four [ThemeData] a [MaterialApp] takes, and which one it shows.
typedef AppThemeSet = ({
  ThemeData theme,
  ThemeData darkTheme,
  ThemeData highContrastTheme,
  ThemeData highContrastDarkTheme,
  ThemeMode themeMode,
});

/// The app's themes from the General settings: the selected custom theme
/// (fixed brightness, so the lighting mode does not apply) or the built-in
/// accent [accentColor] in the chosen lighting mode. Each has a
/// high-contrast variant for `MediaQuery.highContrast`, and the global
/// borders switch overrides the theme's own borders choice.
AppThemeSet appThemeSetFor(
  DashboardSettingsController settings, {
  required Color accentColor,
  required bool monochrome,
}) {
  final bool? borders = settings.bordersOverride;
  final AppCustomTheme? custom = settings.activeCustomTheme;
  if (custom != null) {
    final ThemeData normal = AppTheme.custom(custom, showBorders: borders);
    final ThemeData contrast = AppTheme.custom(
      custom,
      showBorders: borders,
      highContrast: true,
    );
    return (
      theme: normal,
      darkTheme: normal,
      highContrastTheme: contrast,
      highContrastDarkTheme: contrast,
      themeMode: custom.brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
    );
  }
  ThemeData build(Brightness brightness, {required bool highContrast}) =>
      brightness == Brightness.dark
      ? AppTheme.dark(
          seedColor: accentColor,
          monochrome: monochrome,
          highContrast: highContrast,
          showBorders: borders ?? true,
        )
      : AppTheme.light(
          seedColor: accentColor,
          monochrome: monochrome,
          highContrast: highContrast,
          showBorders: borders ?? true,
        );
  return (
    theme: build(Brightness.light, highContrast: false),
    darkTheme: build(Brightness.dark, highContrast: false),
    highContrastTheme: build(Brightness.light, highContrast: true),
    highContrastDarkTheme: build(Brightness.dark, highContrast: true),
    themeMode: switch (settings.lightingMode) {
      AppLightingMode.device => ThemeMode.system,
      AppLightingMode.light => ThemeMode.light,
      AppLightingMode.dark => ThemeMode.dark,
    },
  );
}
