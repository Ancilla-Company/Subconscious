import 'package:flutter/material.dart';

import '../tokens/app_radii.dart';

/// Visual size of an [AppIconButton].
enum AppIconButtonSize {
  /// 22 dp, for a control nested inside a 32 dp control, such as the close
  /// button of a file tab sized to match the app's regular 32 dp buttons.
  tiny(22),

  /// 24 dp, for a control inside another, slightly larger control.
  small(24),

  /// 32 dp, for dense desktop toolbars and panel headers.
  compact(32),

  /// 40 dp, the default for touch layouts.
  regular(40);

  const AppIconButtonSize(this.dimension);
  final double dimension;
}

/// The [ButtonStyle] of an [AppIconButton], for controls that must be built on
/// another Material widget (a popup menu trigger) yet look identical.
ButtonStyle appIconButtonStyle(
  BuildContext context, {
  AppIconButtonSize size = AppIconButtonSize.compact,
  double? minTouchTarget,
  bool selected = false,
  bool outlined = false,
}) {
  final ColorScheme colors = Theme.of(context).colorScheme;
  final double dimension = <double>[
    size.dimension,
    minTouchTarget ?? 0,
  ].reduce((double a, double b) => a > b ? a : b);
  return IconButton.styleFrom(
    // Outlined buttons sit beside form fields, so they take the field look:
    // the `surfaceContainerLowest` fill and an `outlineVariant` border.
    backgroundColor: selected
        ? colors.secondaryContainer
        : outlined
        ? colors.surfaceContainerLowest
        : null,
    foregroundColor: selected ? colors.onSecondaryContainer : null,
    side: outlined ? BorderSide(color: colors.outlineVariant) : null,
    minimumSize: Size.square(dimension),
    fixedSize: Size.square(dimension),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: const RoundedRectangleBorder(borderRadius: AppRadii.standard),
  );
}

/// The app's one icon button: flat, 3px corners, a tooltip, and a
/// `secondaryContainer` fill while [selected].
///
/// [minTouchTarget] raises the tappable box above the visual size (mobile
/// layouts pass 44 to 48); the button fills the whole box.
final class AppIconButton extends StatelessWidget {
  const AppIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.selectedIcon,
    this.selected = false,
    this.size = AppIconButtonSize.compact,
    this.minTouchTarget,
    this.iconSize,
    this.busy = false,
    this.destructive = false,
    this.outlined = false,
    this.foregroundColor,
    this.iconBuilder,
    super.key,
  });

  /// Builds a custom glyph instead of drawing [icon] (for example a tinted SVG
  /// for a plugin's rail icon). It receives the resolved glyph colour and size
  /// so the custom icon matches the button's selected/disabled state. [icon] is
  /// still required as the fallback used while [busy].
  final Widget Function(Color color, double size)? iconBuilder;

  /// Draws the button like a form field (field fill and border). Use it for
  /// the actions that sit next to or act on fields: copy a value, add or
  /// remove an item, save or cancel a form. Toolbar buttons stay flat.
  final bool outlined;

  final IconData icon;

  /// Icon shown while [selected]; defaults to [icon].
  final IconData? selectedIcon;
  final String tooltip;

  /// Null disables the button.
  final VoidCallback? onPressed;
  final bool selected;
  final AppIconButtonSize size;

  /// Minimum width and height of the tappable area; null uses the [size].
  final double? minTouchTarget;

  /// Glyph size. Null picks the kit default: 17 for an [outlined] button (it
  /// sits beside a field) and 20 for a flat toolbar button.
  final double? iconSize;

  /// Replaces the icon with a small spinner while work is in progress.
  final bool busy;

  /// Tints the icon with the error colour (delete, remove).
  final bool destructive;

  /// Overrides the icon colour for a button on a tinted surface, such as a
  /// toast's close button, which uses the toast's text colour. Null keeps the
  /// kit colour.
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final double dimension = <double>[
      size.dimension,
      minTouchTarget ?? 0,
    ].reduce((double a, double b) => a > b ? a : b);
    final double glyph = iconSize ?? (outlined ? 17 : 20);
    final Color resolvedColor =
        foregroundColor ??
        (destructive
            ? colors.error
            : selected
            ? colors.onSecondaryContainer
            : colors.onSurfaceVariant);
    Widget glyphFor(bool isSelected) {
      if (busy) return _spinner(glyph);
      if (iconBuilder != null) return iconBuilder!(resolvedColor, glyph);
      return Icon(isSelected ? (selectedIcon ?? icon) : icon, size: glyph);
    }

    return SizedBox.square(
      dimension: dimension,
      child: IconButton(
        constraints: BoxConstraints.tightFor(
          width: dimension,
          height: dimension,
        ),
        padding: EdgeInsets.zero,
        isSelected: selected,
        tooltip: tooltip,
        onPressed: onPressed,
        icon: glyphFor(false),
        selectedIcon: glyphFor(true),
        style: IconButton.styleFrom(
          backgroundColor: selected
              ? colors.secondaryContainer
              : outlined
              ? colors.surfaceContainerLowest
              : null,
          foregroundColor:
              foregroundColor ??
              (destructive
                  ? colors.error
                  : selected
                  ? colors.onSecondaryContainer
                  : null),
          side: outlined ? BorderSide(color: colors.outlineVariant) : null,
          minimumSize: Size.square(dimension),
          // The form theme sets VisualDensity.compact, which shrinks a Material
          // button by 8 dp. Centred in its box, that left 4 dp of dead space
          // on every side. Pin the size so the fill is the full box.
          fixedSize: Size.square(dimension),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const RoundedRectangleBorder(borderRadius: AppRadii.standard),
        ),
      ),
    );
  }

  Widget _spinner(double glyph) => SizedBox.square(
    dimension: glyph - 6,
    child: const CircularProgressIndicator(strokeWidth: 2),
  );
}
