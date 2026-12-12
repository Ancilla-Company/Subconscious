import 'package:flutter/material.dart';

import '../tokens/app_a11y.dart';
import '../tokens/app_radii.dart';

/// A compact horizontal toolbar surface (editor ribbons, find bars): a
/// `surfaceContainerLow` strip with 3px corners that wraps its [children] onto
/// more lines when narrow. Use `AppIconButton` for the buttons and
/// [AppToolbarDivider] between groups.
///
/// [trailing] widgets are pinned to the right edge and never wrap (a save
/// button, a dictation button); [children] wrap in the space left of them. A
/// toolbar with only [trailing] widgets is a one-line strip.
final class AppToolbar extends StatelessWidget {
  const AppToolbar({
    required this.children,
    this.trailing = const <Widget>[],
    this.label,
    super.key,
  });

  final List<Widget> children;
  final List<Widget> trailing;

  /// Screen-reader name of the group (for example Text formatting).
  final String? label;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Widget wrap = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
    return Semantics(
      container: true,
      label: label,
      child: ClipRRect(
        borderRadius: AppRadii.standard,
        child: ColoredBox(
          color: colors.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: trailing.isEmpty
                ? wrap
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: wrap),
                      // One 32 dp line, centred, so a divider between trailing
                      // buttons lines up with them (and with the first line of
                      // a wrapped toolbar).
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: AppA11y.scaledHeight(context, 32),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: trailing,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// A thin vertical rule between groups of buttons in an [AppToolbar].
final class AppToolbarDivider extends StatelessWidget {
  const AppToolbarDivider({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    child: SizedBox(
      width: 1,
      height: 20,
      child: ColoredBox(color: Theme.of(context).colorScheme.outlineVariant),
    ),
  );
}

/// A small toggle that shows a short text label (the case, whole-word and
/// regex options of a find bar). 28dp square, 4px corners, filled with
/// `secondaryContainer` while [selected].
final class AppTextToggle extends StatelessWidget {
  const AppTextToggle({
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onPressed,
    this.underline = false,
    this.semanticLabel,
    super.key,
  });

  /// The visible text (Aa, .*). Hidden from screen readers.
  final String label;

  /// Hover text and, unless [semanticLabel] is set, the accessible name (Match case).
  final String tooltip;

  /// Overrides [tooltip] as the screen-reader name.
  final bool selected;
  final bool underline;
  final VoidCallback onPressed;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        toggled: selected,
        label: semanticLabel ?? tooltip,
        child: SizedBox(
          width: AppA11y.touchTarget(context, null) ?? 28,
          height: AppA11y.scaledHeight(
            context,
            AppA11y.touchTarget(context, null) ?? 28,
          ),
          child: Material(
            color: selected ? colors.secondaryContainer : Colors.transparent,
            borderRadius: AppRadii.standard,
            child: InkWell(
              borderRadius: AppRadii.standard,
              canRequestFocus: false,
              onTap: onPressed,
              child: Center(
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: AppA11y.weight(
                        context,
                        selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                      decoration: underline
                          ? TextDecoration.underline
                          : TextDecoration.none,
                      color: selected
                          ? colors.onSecondaryContainer
                          : colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
