import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'markdown/markdown_ribbon.dart' show shortcutPrefix;

/// The tools above a plain text editor: find and replace, go to line, moving
/// and copying lines, and word wrap. [trailing] holds the tools every text
/// file has (dictation, save), pinned to the right.
final class TextRibbon extends StatelessWidget {
  const TextRibbon({
    required this.wrap,
    required this.onWrapChanged,
    required this.onFind,
    required this.onGoToLine,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onDuplicate,
    required this.onDeleteLine,
    this.trailing = const <Widget>[],
    super.key,
  });

  final bool wrap;
  final ValueChanged<bool> onWrapChanged;
  final VoidCallback onFind;
  final VoidCallback onGoToLine;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onDuplicate;
  final VoidCallback onDeleteLine;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final String mod = shortcutPrefix;
    Widget button(IconData icon, String tooltip, VoidCallback onPressed) =>
        AppIconButton(icon: icon, tooltip: tooltip, onPressed: onPressed);

    return AppToolbar(
      trailing: trailing,
      children: <Widget>[
        button(
          FluentIcons.search_20_regular,
          context.tr('editor.ribbon.findReplace', 'Find and replace ({mod}F)', args: <String, Object?>{'mod': mod}),
          onFind,
        ),
        button(
          FluentIcons.number_symbol_20_regular,
          context.tr('editor.ribbon.goToLine', 'Go to line ({mod}G)', args: <String, Object?>{'mod': mod}),
          onGoToLine,
        ),
        const AppToolbarDivider(),
        button(
          FluentIcons.arrow_up_20_regular,
          context.tr('editor.ribbon.moveLineUp', 'Move line up (Alt+Up)'),
          onMoveUp,
        ),
        button(
          FluentIcons.arrow_down_20_regular,
          context.tr('editor.ribbon.moveLineDown', 'Move line down (Alt+Down)'),
          onMoveDown,
        ),
        button(
          FluentIcons.copy_20_regular,
          context.tr('editor.ribbon.duplicateLine', 'Duplicate line (Shift+Alt+Down)'),
          onDuplicate,
        ),
        button(
          FluentIcons.delete_20_regular,
          context.tr('editor.ribbon.deleteLine', 'Delete line ({mod}Shift+K)', args: <String, Object?>{'mod': mod}),
          onDeleteLine,
        ),
        const AppToolbarDivider(),
        AppIconButton(
          icon: FluentIcons.text_wrap_20_regular,
          tooltip: wrap
              ? context.tr('editor.ribbon.wrapOn', 'Word wrap: on (Alt+Z)')
              : context.tr('editor.ribbon.wrapOff', 'Word wrap: off (Alt+Z)'),
          selected: wrap,
          onPressed: () => onWrapChanged(!wrap),
        ),
      ],
    );
  }
}
