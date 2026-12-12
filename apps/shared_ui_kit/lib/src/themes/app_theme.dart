import 'package:flutter/material.dart';

import '../tokens/app_colors.dart';
import 'app_button_theme.dart';
import 'app_custom_theme.dart';

/// Shared Material theme assembled from raw design tokens.
///
/// * [light] / [dark]: the built-in themes from an accent seed.
/// * [custom]: a user's [AppCustomTheme] (created through the assistant).
/// * `highContrast: true`: the variant for `MediaQuery.highContrast`
///   (`MaterialApp.highContrastTheme`): text at 7:1 or more on every surface
///   and strong outlines.
/// * `showBorders: false`: field, card and outline borders are hidden (the
///   `outlineVariant` role is transparent); panel dividers still highlight on
///   hover. [AppThemeColors.showBorders] reports it.
abstract final class AppTheme {
  static ThemeData light({
    Color seedColor = AppColors.seed,
    bool monochrome = false,
    bool highContrast = false,
    bool showBorders = true,
  }) => _build(
    seedColor: seedColor,
    brightness: Brightness.light,
    monochrome: monochrome,
    highContrast: highContrast,
    showBorders: showBorders,
  );

  static ThemeData dark({
    Color seedColor = AppColors.seed,
    bool monochrome = false,
    bool highContrast = false,
    bool showBorders = true,
  }) => _build(
    seedColor: seedColor,
    brightness: Brightness.dark,
    monochrome: monochrome,
    highContrast: highContrast,
    showBorders: showBorders,
  );

  /// [theme] as a [ThemeData]. [showBorders] overrides the theme's own
  /// choice when not null (the global borders switch).
  static ThemeData custom(
    AppCustomTheme theme, {
    bool highContrast = false,
    bool? showBorders,
  }) {
    final bool borders = showBorders ?? theme.showBorders;
    ColorScheme scheme = theme.colorScheme();
    if (highContrast) scheme = _strengthen(scheme);
    return _assemble(
      scheme,
      theme.themeColors().copyWith(showBorders: borders),
    );
  }

  static ThemeData _build({
    required Color seedColor,
    required Brightness brightness,
    required bool monochrome,
    required bool highContrast,
    required bool showBorders,
  }) {
    ColorScheme colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
      dynamicSchemeVariant: monochrome
          ? DynamicSchemeVariant.monochrome
          : DynamicSchemeVariant.tonalSpot,
      contrastLevel: highContrast ? 1.0 : 0.0,
    );
    if (highContrast) colorScheme = _strengthen(colorScheme);
    return _assemble(
      colorScheme,
      AppThemeColors(showBorders: showBorders),
    );
  }

  /// High-contrast adjustments on top of a scheme: text and icons at 7:1 or
  /// more on every surface (black or white where the scheme's own colour is
  /// weaker) and outlines strong enough to see.
  static ColorScheme _strengthen(ColorScheme s) {
    final List<Color> surfaces = <Color>[
      s.surface,
      s.surfaceContainerLowest,
      s.surfaceContainerLow,
      s.surfaceContainer,
      s.surfaceContainerHigh,
      s.surfaceContainerHighest,
    ];
    Color text(Color current) => surfaces.every(
          (Color surface) => appContrastRatio(current, surface) >= 7,
        )
        ? current
        : appReadableOn(s.surface);
    Color on(Color current, Color background) =>
        appContrastRatio(current, background) >= 7
        ? current
        : appReadableOn(background);
    final Color onSurface = text(s.onSurface);
    final Color outline = Color.lerp(onSurface, s.surface, 0.2)!;
    return s.copyWith(
      onSurface: onSurface,
      onSurfaceVariant: text(s.onSurfaceVariant),
      onPrimary: on(s.onPrimary, s.primary),
      onSecondary: on(s.onSecondary, s.secondary),
      onPrimaryContainer: on(s.onPrimaryContainer, s.primaryContainer),
      onSecondaryContainer: on(s.onSecondaryContainer, s.secondaryContainer),
      onError: on(s.onError, s.error),
      onErrorContainer: on(s.onErrorContainer, s.errorContainer),
      outline: outline,
      outlineVariant: outline,
    );
  }

  static ThemeData _assemble(ColorScheme scheme, AppThemeColors extras) {
    // Hidden borders: the role every kit border and rule is drawn in becomes
    // transparent, so fields, cards and outlines lose their edge everywhere.
    final ColorScheme colorScheme = extras.showBorders
        ? scheme
        : scheme.copyWith(outlineVariant: scheme.outlineVariant.withAlpha(0));
    return ThemeData(
      colorScheme: colorScheme,
      extensions: <ThemeExtension<dynamic>>[extras],
      scaffoldBackgroundColor: colorScheme.surface,
      // Every button in the app is a kit button, wherever it is placed.
      filledButtonTheme: AppButtonStyles.filled(),
      outlinedButtonTheme: AppButtonStyles.outlined(colorScheme),
      textButtonTheme: AppButtonStyles.text(),
      iconButtonTheme: AppButtonStyles.icon(),
      segmentedButtonTheme: AppButtonStyles.segmented(colorScheme),
      useMaterial3: true,
    );
  }
}
