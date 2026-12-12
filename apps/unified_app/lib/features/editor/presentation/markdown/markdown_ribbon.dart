import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'markdown_commands.dart';

/// How a markdown file is shown.
enum MarkdownViewMode {
  /// The source, with live styling.
  edit,

  /// The source beside the rendered result.
  split,

  /// The rendered result only.
  preview,
}

/// Whether shortcuts use Cmd rather than Ctrl on this platform.
bool get usesCommandKey =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// The modifier name for tooltips, such as `Ctrl+`.
String get shortcutPrefix => usesCommandKey ? 'Cmd+' : 'Ctrl+';

/// The formatting ribbon above a markdown editor.
///
/// It only offers what the markdown source can express, and every command is
/// a plain edit of the source text. Its buttons share the sidebar's look:
/// 32 px tall, with a 4 px radius and 20 px icons.
final class MarkdownRibbon extends StatelessWidget {
  const MarkdownRibbon({
    required this.mode,
    required this.onModeChanged,
    required this.onInline,
    required this.onHeading,
    required this.onPrefix,
    required this.onCodeBlock,
    required this.onLink,
    required this.onFind,
    this.trailing = const <Widget>[],
    super.key,
  });

  /// Tools pinned to the right edge of the ribbon.
  final List<Widget> trailing;

  final MarkdownViewMode mode;
  final ValueChanged<MarkdownViewMode> onModeChanged;
  final ValueChanged<InlineMark> onInline;
  final ValueChanged<int> onHeading;
  final ValueChanged<LinePrefix> onPrefix;
  final VoidCallback onCodeBlock;
  final VoidCallback onLink;
  final VoidCallback onFind;

  @override
  Widget build(BuildContext context) {
    final bool editable = mode != MarkdownViewMode.preview;
    final String mod = shortcutPrefix;

    Widget button({
      required IconData icon,
      required String tooltip,
      required VoidCallback onPressed,
      bool selected = false,
      bool enabled = true,
    }) => AppIconButton(
      icon: icon,
      tooltip: tooltip,
      selected: selected,
      onPressed: enabled ? onPressed : null,
    );

    return AppToolbar(
      trailing: trailing,
      children: <Widget>[
        button(
          icon: FluentIcons.text_bold_20_regular,
          tooltip: context.tr('editor.ribbon.bold', 'Bold ({mod}B)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onInline(InlineMark.bold),
        ),
        button(
          icon: FluentIcons.text_italic_20_regular,
          tooltip: context.tr('editor.ribbon.italic', 'Italic ({mod}I)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onInline(InlineMark.italic),
        ),
        button(
          icon: FluentIcons.text_strikethrough_20_regular,
          tooltip: context.tr('editor.ribbon.strikethrough', 'Strikethrough ({mod}Shift+X)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onInline(InlineMark.strike),
        ),
        button(
          icon: FluentIcons.code_20_regular,
          tooltip: context.tr('editor.ribbon.inlineCode', 'Inline code ({mod}E)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onInline(InlineMark.code),
        ),
        button(
          icon: FluentIcons.link_20_regular,
          tooltip: context.tr('editor.ribbon.link', 'Link ({mod}K)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: onLink,
        ),
        const AppToolbarDivider(),
        button(
          icon: FluentIcons.text_header_1_20_regular,
          tooltip: context.tr('editor.ribbon.heading1', 'Heading 1 ({mod}1)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onHeading(1),
        ),
        button(
          icon: FluentIcons.text_header_2_20_regular,
          tooltip: context.tr('editor.ribbon.heading2', 'Heading 2 ({mod}2)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onHeading(2),
        ),
        button(
          icon: FluentIcons.text_header_3_20_regular,
          tooltip: context.tr('editor.ribbon.heading3', 'Heading 3 ({mod}3)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onHeading(3),
        ),
        const AppToolbarDivider(),
        button(
          icon: FluentIcons.text_bullet_list_20_regular,
          tooltip: context.tr('editor.ribbon.bulletedList', 'Bulleted list ({mod}Shift+L)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onPrefix(LinePrefix.bullet),
        ),
        button(
          icon: FluentIcons.text_number_list_ltr_20_regular,
          tooltip: context.tr('editor.ribbon.numberedList', 'Numbered list ({mod}Shift+O)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onPrefix(LinePrefix.numbered),
        ),
        button(
          icon: FluentIcons.task_list_ltr_20_regular,
          tooltip: context.tr('editor.ribbon.taskList', 'Task list ({mod}Shift+T)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onPrefix(LinePrefix.task),
        ),
        button(
          icon: FluentIcons.text_quote_20_regular,
          tooltip: context.tr('editor.ribbon.quote', 'Quote ({mod}Shift+Q)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: () => onPrefix(LinePrefix.quote),
        ),
        button(
          icon: FluentIcons.code_block_20_regular,
          tooltip: context.tr('editor.ribbon.codeBlock', 'Code block ({mod}Shift+K)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: onCodeBlock,
        ),
        const AppToolbarDivider(),
        button(
          icon: FluentIcons.search_20_regular,
          tooltip: context.tr('editor.ribbon.findReplace', 'Find and replace ({mod}F)', args: <String, Object?>{'mod': mod}),
          enabled: editable,
          onPressed: onFind,
        ),
        const AppToolbarDivider(),
        button(
          icon: FluentIcons.edit_20_regular,
          tooltip: context.tr('editor.ribbon.modeEdit', 'Edit'),
          selected: mode == MarkdownViewMode.edit,
          onPressed: () => onModeChanged(MarkdownViewMode.edit),
        ),
        button(
          icon: FluentIcons.layout_column_two_20_regular,
          tooltip: context.tr('editor.ribbon.modeSplit', 'Edit and preview side by side'),
          selected: mode == MarkdownViewMode.split,
          onPressed: () => onModeChanged(MarkdownViewMode.split),
        ),
        button(
          icon: FluentIcons.eye_20_regular,
          tooltip: context.tr('editor.ribbon.modePreview', 'Preview'),
          selected: mode == MarkdownViewMode.preview,
          onPressed: () => onModeChanged(MarkdownViewMode.preview),
        ),
      ],
    );
  }
}
