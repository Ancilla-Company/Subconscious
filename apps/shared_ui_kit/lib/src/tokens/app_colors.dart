import 'package:flutter/material.dart';

/// Raw color tokens shared by all Flutter presentation platforms.
abstract final class AppColors {
  static const Color seed = Color(0xFF7C6FE0);
  static const Color surface = Color(0xFFF8F7FC);
  static const Color onSurface = Color(0xFF211F2B);

  /// Status indicator colours (engine / device connection). Used by
  /// `AppStatusDot`; never hard-code `Colors.green` / `red` / `amber`.
  static const Color statusConnected = Color(0xFF2E9E5B);
  static const Color statusConnecting = Color(0xFFB07A00);
  static const Color statusDisconnected = Color(0xFFD64545);

  /// Background of a text-search match in the editor and the markdown preview.
  /// Translucent so it works over light and dark surfaces.
  static const Color highlightFind = Color(0x59FFC107);

  /// Background of the current (selected) search match.
  static const Color highlightFindCurrent = Color(0x99FF9800);

  /// Warning banner colours. Amber whatever the accent, so a conflict never
  /// blends into a neutral (monochrome) theme.
  static const Color warningContainerLight = Color(0xFFFFF1C2);
  static const Color onWarningContainerLight = Color(0xFF4A3B00);
  static const Color warningContainerDark = Color(0xFF4A3B12);
  static const Color onWarningContainerDark = Color(0xFFFFE9A8);
}

/// The theme-dependent colours that are not [ColorScheme] roles (status dots,
/// find highlights) and whether borders are drawn. Every theme built by
/// `AppTheme` carries one; a custom theme may set its own colours.
///
/// Read it with [AppThemeColors.of]; outside an `AppTheme` it gives the
/// [AppColors] defaults.
@immutable
final class AppThemeColors extends ThemeExtension<AppThemeColors> {
  const AppThemeColors({
    this.statusConnected = AppColors.statusConnected,
    this.statusConnecting = AppColors.statusConnecting,
    this.statusDisconnected = AppColors.statusDisconnected,
    this.highlightFind = AppColors.highlightFind,
    this.highlightFindCurrent = AppColors.highlightFindCurrent,
    this.showBorders = true,
  });

  final Color statusConnected;
  final Color statusConnecting;
  final Color statusDisconnected;
  final Color highlightFind;
  final Color highlightFindCurrent;

  /// False when the theme hides field, card and outline borders (the
  /// `outlineVariant` role is then transparent). Panel dividers still show a
  /// highlighted handle on hover and focus.
  final bool showBorders;

  static const AppThemeColors fallback = AppThemeColors();

  static AppThemeColors of(BuildContext context) =>
      Theme.of(context).extension<AppThemeColors>() ?? fallback;

  @override
  AppThemeColors copyWith({
    Color? statusConnected,
    Color? statusConnecting,
    Color? statusDisconnected,
    Color? highlightFind,
    Color? highlightFindCurrent,
    bool? showBorders,
  }) => AppThemeColors(
    statusConnected: statusConnected ?? this.statusConnected,
    statusConnecting: statusConnecting ?? this.statusConnecting,
    statusDisconnected: statusDisconnected ?? this.statusDisconnected,
    highlightFind: highlightFind ?? this.highlightFind,
    highlightFindCurrent: highlightFindCurrent ?? this.highlightFindCurrent,
    showBorders: showBorders ?? this.showBorders,
  );

  @override
  AppThemeColors lerp(ThemeExtension<AppThemeColors>? other, double t) {
    if (other is! AppThemeColors) return this;
    return AppThemeColors(
      statusConnected: Color.lerp(statusConnected, other.statusConnected, t)!,
      statusConnecting: Color.lerp(statusConnecting, other.statusConnecting, t)!,
      statusDisconnected: Color.lerp(
        statusDisconnected,
        other.statusDisconnected,
        t,
      )!,
      highlightFind: Color.lerp(highlightFind, other.highlightFind, t)!,
      highlightFindCurrent: Color.lerp(
        highlightFindCurrent,
        other.highlightFindCurrent,
        t,
      )!,
      showBorders: t < 0.5 ? showBorders : other.showBorders,
    );
  }
}
