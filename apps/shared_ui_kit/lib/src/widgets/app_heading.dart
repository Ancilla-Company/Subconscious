import 'package:flutter/material.dart';

import '../tokens/app_a11y.dart';

/// A heading with a level (1 to 4) that is both styled and announced as a
/// heading of that level.
///
/// The hierarchy of a panel:
/// - level 1: the panel title, drawn by `AppPanelHeader`. Exactly one per
///   panel (a dialog or sheet is its own context and has its own level 1).
/// - level 2: a section of the panel (`AppSectionHeading`, the default).
/// - level 3: a subsection of a section.
/// - level 4: a minor group inside a subsection.
///
/// Each level has its own text style ([styleFor]), so size and weight show the
/// structure that screen readers announce.
final class AppHeading extends StatelessWidget {
  const AppHeading(this.text, {required this.level, this.style, super.key})
    : assert(level >= 1 && level <= 4, 'level must be 1 to 4');

  final String text;

  /// 1 (panel title) to 4 (minor group).
  final int level;

  /// Merged over the level's default style (for example a font family).
  final TextStyle? style;

  /// The text style of a heading at [level]: 18 bold, 16, 14 bold, 13 bold.
  static TextStyle? styleFor(BuildContext context, int level) {
    final TextTheme text = Theme.of(context).textTheme;
    return switch (level) {
      1 => text.titleMedium?.copyWith(
        fontSize: 18,
        fontWeight: AppA11y.weight(context, FontWeight.bold),
      ),
      // The reference look: the account page's "LAN access" heading.
      2 => text.titleMedium?.copyWith(
        fontWeight: AppA11y.weight(context, FontWeight.w500),
      ),
      3 => text.titleSmall?.copyWith(
        fontWeight: AppA11y.weight(context, FontWeight.w600),
      ),
      _ => text.labelLarge?.copyWith(
        fontWeight: AppA11y.weight(context, FontWeight.w600),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle? base = styleFor(context, level);
    return Semantics(
      header: true,
      headingLevel: level,
      child: Text(text, style: style == null ? base : base?.merge(style) ?? style),
    );
  }
}
