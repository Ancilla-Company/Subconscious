import 'package:flutter/material.dart';

import '../themes/app_button_theme.dart';
import '../tokens/app_radii.dart';

/// The app's one template for form fields, buttons and popups: flat, compact
/// controls with 3px corners. It is identical on every platform (Android, iOS,
/// web, Windows, macOS, Linux), so a screen looks the same wherever it runs.
///
/// Wrap a screen, dialog or sheet in [AppFormTheme] (or `Theme(data:
/// appFormTheme(context))` for popups opened outside the page) and build it
/// from the widgets in this folder. Do not restyle fields or buttons locally;
/// change them here, once, for the whole app.
ThemeData appFormTheme(BuildContext context) {
  final ThemeData base = Theme.of(context);
  final ColorScheme colors = base.colorScheme;
  const BorderRadius radius = AppRadii.standard;
  return base.copyWith(
    visualDensity: VisualDensity.compact,
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: colors.surfaceContainerLowest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      border: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(
          color: colors.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: AppRadii.standard,
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
      hintStyle: TextStyle(
        color: colors.onSurfaceVariant.withValues(alpha: 0.33),
      ),
    ),
    // Buttons come from the one definition in the kit (see AppButtonStyles).
    filledButtonTheme: AppButtonStyles.filled(),
    outlinedButtonTheme: AppButtonStyles.outlined(colors),
    textButtonTheme: AppButtonStyles.text(),
    iconButtonTheme: AppButtonStyles.icon(),
    segmentedButtonTheme: AppButtonStyles.segmented(colors),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    listTileTheme: ListTileThemeData(
      dense: true,
      shape: const RoundedRectangleBorder(borderRadius: radius),
      iconColor: colors.onSurfaceVariant,
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      shape: Border(),
      collapsedShape: Border(),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: colors.outlineVariant),
      ),
      backgroundColor: colors.surfaceContainerLowest,
      side: BorderSide(color: colors.outlineVariant),
      elevation: 0,
      pressElevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    // Same surface as the editor find bar, so menus stand out from the page.
    popupMenuTheme: PopupMenuThemeData(
      color: colors.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 4,
      // 6px gap to the edge on every side once the 2px row spacing is added.
      menuPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.standard,
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll<Color>(
          colors.surfaceContainerLowest,
        ),
        surfaceTintColor: const WidgetStatePropertyAll<Color>(
          Colors.transparent,
        ),
        elevation: const WidgetStatePropertyAll<double>(2),
        shape: WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: colors.outlineVariant),
          ),
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: colors.surface,
      elevation: 0,
      modalElevation: 0,
      showDragHandle: false,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(AppRadii.value)),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: colors.inverseSurface,
      contentTextStyle: TextStyle(color: colors.onInverseSurface),
      actionTextColor: colors.inversePrimary,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: radius),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: WidgetStatePropertyAll<Color>(colors.outlineVariant),
    ),
    // One scrollbar for every scrollable in a form, field, dialog or sheet:
    // the app's 3px corner (not a pill) and flush to the content edge (no
    // inset), so a multi-line field's scrollbar sits against its border.
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(AppRadii.value),
      crossAxisMargin: 0,
      mainAxisMargin: 0,
      thumbColor: WidgetStatePropertyAll<Color>(
        colors.onSurfaceVariant.withValues(alpha: 0.4),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: colors.inverseSurface,
        borderRadius: radius,
      ),
      textStyle: TextStyle(color: colors.onInverseSurface, fontSize: 12),
      waitDuration: const Duration(milliseconds: 500),
    ),
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    appBarTheme: AppBarThemeData(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
    ),
  );
}

/// Applies [appFormTheme] to [child].
final class AppFormTheme extends StatelessWidget {
  const AppFormTheme({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Theme(data: appFormTheme(context), child: child);
}
