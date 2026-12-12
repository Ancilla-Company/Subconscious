import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'indent_style.dart';
import 'markdown/markdown_ribbon.dart' show shortcutPrefix;

/// The tools above a code editor: find, go to line, comments and indentation,
/// moving and copying lines, folding and word wrap. Each is also a key, shown
/// in the tooltip, so the ribbon is a menu of what the keys do.
///
/// [trailing] holds the tools every text file has (dictation, save), pinned to
/// the right.
final class CodeRibbon extends StatelessWidget {
  const CodeRibbon({
    required this.wrap,
    required this.onWrapChanged,
    required this.onFind,
    required this.onGoToLine,
    required this.onComment,
    required this.onIndent,
    required this.onOutdent,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onDuplicate,
    required this.onDeleteLine,
    required this.onFoldAll,
    required this.onUnfoldAll,
    required this.indent,
    required this.detectedIndent,
    required this.indentChosen,
    required this.onIndentChanged,
    this.trailing = const <Widget>[],
    super.key,
  });

  final bool wrap;
  final ValueChanged<bool> onWrapChanged;
  final VoidCallback onFind;
  final VoidCallback onGoToLine;
  final VoidCallback onComment;
  final VoidCallback onIndent;
  final VoidCallback onOutdent;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onDuplicate;
  final VoidCallback onDeleteLine;
  final VoidCallback onFoldAll;
  final VoidCallback onUnfoldAll;

  /// The indentation in use, what the file's own text suggests, whether the
  /// user picked one, and the callback for a pick (null returns to automatic).
  final IndentStyle indent;
  final IndentStyle detectedIndent;
  final bool indentChosen;
  final ValueChanged<IndentStyle?> onIndentChanged;
  final List<Widget> trailing;

  static const List<IndentStyle> _choices = <IndentStyle>[
    IndentStyle(useTabs: false, width: 2),
    IndentStyle(useTabs: false, width: 3),
    IndentStyle(useTabs: false, width: 4),
    IndentStyle(useTabs: false, width: 8),
    IndentStyle(useTabs: true, width: 2),
    IndentStyle(useTabs: true, width: 4),
    IndentStyle(useTabs: true, width: 8),
  ];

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
          FluentIcons.code_text_20_regular,
          context.tr('editor.ribbon.comment', 'Comment or uncomment lines ({mod}/)', args: <String, Object?>{'mod': mod}),
          onComment,
        ),
        button(
          FluentIcons.text_indent_decrease_20_regular,
          context.tr('editor.ribbon.outdent', 'Outdent (Shift+Tab, {mod}[)', args: <String, Object?>{'mod': mod}),
          onOutdent,
        ),
        button(
          FluentIcons.text_indent_increase_20_regular,
          context.tr('editor.ribbon.indent', 'Indent (Tab, {mod}])', args: <String, Object?>{'mod': mod}),
          onIndent,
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
        button(
          FluentIcons.arrow_collapse_all_20_regular,
          context.tr('editor.ribbon.foldAll', 'Fold all blocks'),
          onFoldAll,
        ),
        button(
          FluentIcons.arrow_expand_all_20_regular,
          context.tr('editor.ribbon.unfoldAll', 'Unfold all blocks'),
          onUnfoldAll,
        ),
        const AppToolbarDivider(),
        Tooltip(
          message: context.tr(
            'editor.ribbon.indentationTip',
            'Indentation: what Tab and new lines insert, and how wide a tab '
                'is drawn. Auto reads it from the file.',
          ),
          child: SizedBox(
            width: 156,
            child: AppCompactDropdown<IndentStyle?>(
              semanticLabel: context.tr('editor.ribbon.indentation', 'Indentation'),
              value: indentChosen ? indent : null,
              onChanged: onIndentChanged,
              items: <DropdownMenuItem<IndentStyle?>>[
                DropdownMenuItem<IndentStyle?>(
                  child: Text(
                    context.tr(
                      'editor.ribbon.indentAuto',
                      'Auto: {style}',
                      args: <String, Object?>{
                        'style': detectedIndent.localizedLabel(context),
                      },
                    ),
                  ),
                ),
                for (final IndentStyle choice in _choices)
                  DropdownMenuItem<IndentStyle?>(
                    value: choice,
                    child: Text(choice.localizedLabel(context)),
                  ),
              ],
            ),
          ),
        ),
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
