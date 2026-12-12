import 'package:flutter/widgets.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// How a source file is indented, so that Tab and Enter follow the file's own
/// habit instead of imposing one.
final class IndentStyle {
  const IndentStyle({required this.useTabs, required this.width});

  /// Whether one indent level is a tab character.
  final bool useTabs;

  /// Columns in one indent level when spaces are used.
  final int width;

  /// The text of one indent level.
  String get unit => useTabs ? '\t' : ' ' * width;

  /// A short name for menus, such as `Spaces: 4` or `Tabs: 4`. For tabs the
  /// number is how wide a tab is drawn.
  String get label => useTabs ? 'Tabs: $width' : 'Spaces: $width';

  /// [label] in the app's language.
  String localizedLabel(BuildContext context) => useTabs
      ? context.tr(
          'editor.indent.tabs',
          'Tabs: {width}',
          args: <String, Object?>{'width': width},
        )
      : context.tr(
          'editor.indent.spaces',
          'Spaces: {width}',
          args: <String, Object?>{'width': width},
        );

  @override
  bool operator ==(Object other) =>
      other is IndentStyle && other.useTabs == useTabs && other.width == width;

  @override
  int get hashCode => Object.hash(useTabs, width);

  /// Reads the indentation habit of [text].
  ///
  /// Whichever of tab-indented or space-indented lines is more common decides
  /// whether Tab inserts a tab. For spaces the width is the step the file most
  /// often indents by: how many columns a line sits deeper than the line above
  /// it. (Counting columns alone mistakes a two-space file whose lines are
  /// mostly two levels deep for a four-space one, and every new line then gets
  /// twice the indent.) Go files default to tabs when there is no evidence
  /// either way.
  static IndentStyle detect(String text, {String path = ''}) {
    int tabLines = 0;
    int spaceLines = 0;
    // How often a line is this many columns deeper than the one above it.
    final List<int> steps = List<int>.filled(9, 0);
    int previous = 0;
    int cursor = 0;
    int scanned = 0;
    final int length = text.length;
    while (cursor < length && scanned < 4000) {
      scanned++;
      final int first = text.codeUnitAt(cursor);
      int spaces = 0;
      while (cursor + spaces < length &&
          text.codeUnitAt(cursor + spaces) == 0x20) {
        spaces++;
      }
      final int after = cursor + spaces;
      final bool blank =
          after >= length ||
          text.codeUnitAt(after) == 0x0A ||
          text.codeUnitAt(after) == 0x0D;
      if (!blank) {
        if (first == 0x09) {
          tabLines++;
          previous = 0;
        } else {
          if (spaces >= 2) spaceLines++;
          final int step = spaces - previous;
          if (step >= 1 && step <= 8) steps[step]++;
          previous = spaces;
        }
      }
      final int newline = text.indexOf('\n', cursor);
      if (newline < 0) break;
      cursor = newline + 1;
    }
    final bool goFile = path.toLowerCase().endsWith('.go');
    final bool useTabs =
        tabLines > spaceLines || (tabLines == spaceLines && goFile);
    // Only the usual widths count; odd steps come from aligned continuations.
    int width = 4;
    int best = 0;
    for (final int candidate in const <int>[4, 2, 3, 8]) {
      if (steps[candidate] > best) {
        best = steps[candidate];
        width = candidate;
      }
    }
    return IndentStyle(useTabs: useTabs, width: width);
  }
}
