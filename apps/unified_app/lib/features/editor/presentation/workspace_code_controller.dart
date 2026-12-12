import 'package:flutter/material.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:highlight/highlight.dart' show Mode;
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'code_commands.dart';
import 'indent_style.dart';
import 'tab_display.dart';

/// Starts a new line the way [CodeCommands.enter] does, for a line break that
/// arrives as typed text (a soft keyboard, an input method) rather than as the
/// Enter key.
///
/// The package's own version counts spaces only, so it drops the indentation
/// of any line indented with tabs.
final class CopyIndentModifier extends CodeModifier {
  const CopyIndentModifier(this.indent, {this.indentAfterColon = true})
    : super('\n');

  /// The file's current indentation, which the user can change.
  final IndentRef indent;
  final bool indentAfterColon;

  @override
  TextEditingValue? updateString(
    String text,
    TextSelection sel,
    EditorParams params,
  ) => CodeCommands.enter(
    TextEditingValue(text: text, selection: sel),
    indent: indent.style,
    indentAfterColon: indentAfterColon,
  );
}

/// The indentation of a file, held in a box so that the controller and its
/// Enter modifier see a change the user makes in the toolbar.
final class IndentRef {
  IndentRef(this.style);
  IndentStyle style;
}

/// The code editor's controller, adjusted so that it never changes text the
/// user did not type.
///
/// It keeps tabs as tabs, indents with the file's own habit, and turns Tab on
/// a selection into an indent. The package's default replaces the selected
/// text with spaces, which silently deletes it. It also paints find matches
/// behind the text.
final class WorkspaceCodeController extends CodeController {
  WorkspaceCodeController({
    required String text,
    required Mode? language,
    required IndentStyle indent,
    bool indentAfterColon = true,
  }) : this._(
         text: text,
         language: language,
         ref: IndentRef(indent),
         indentAfterColon: indentAfterColon,
       );

  WorkspaceCodeController._({
    required String text,
    required super.language,
    required IndentRef ref,
    required this.indentAfterColon,
  }) : _indent = ref,
       super(
         text: text,
         // The package also offers modifiers that close brackets and quotes
         // and pull a closing brace back a level. They are left out: the
         // first inserts text nobody typed, and the second edits text before
         // the caret, which the package's own edit tracking mishandles.
         // (Closing brackets and quotes is done by AutoCloseFormatter.)
         modifiers: <CodeModifier>[
           CopyIndentModifier(ref, indentAfterColon: indentAfterColon),
         ],
         params: EditorParams(tabSpaces: ref.style.width),
       );

  final IndentRef _indent;

  /// How the file is indented: what Tab and Enter insert, and how wide a tab
  /// character is drawn. Changing it changes nothing in the text.
  IndentStyle get indent => _indent.style;

  set indent(IndentStyle value) {
    if (value == _indent.style) return;
    _indent.style = value;
    notifyListeners();
  }

  /// Whether a line ending in a colon starts an indented block (Python, YAML).
  final bool indentAfterColon;

  List<TextRange> _matches = const <TextRange>[];
  int _currentMatch = -1;

  /// Paints [matches] (offsets into the shown text) behind the text, with the
  /// one at [current] stressed.
  void setMatches(List<TextRange> matches, int current) {
    _matches = matches;
    _currentMatch = current;
    notifyListeners();
  }

  /// The Enter key: a new line at the indentation of this one.
  void enter() {
    value = CodeCommands.enter(
      value,
      indent: indent,
      indentAfterColon: indentAfterColon,
    );
  }

  /// Applies [edit] to the shown text and selection, if it has a result.
  void apply(TextEditingValue? edit) {
    if (edit == null) return;
    value = edit.copyWith(composing: TextRange.empty);
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    bool? withComposing,
  }) {
    TextSpan span = super.buildTextSpan(
      context: context,
      style: style,
      withComposing: withComposing,
    );
    // The text is checked first so the common tab-free file pays nothing.
    if (text.contains('\t')) {
      span = TabDisplay.expand(
        span,
        style ?? const TextStyle(),
        columns: indent.width,
      );
    }
    if (_matches.isEmpty) return span;
    return _paintMatches(span);
  }

  TextSpan _paintMatches(TextSpan root) {
    int offset = 0;
    int index = 0;
    final Color matchColor = AppColors.highlightFind;
    final Color currentColor = AppColors.highlightFindCurrent;

    // Cuts [text] into runs, the parts inside a match getting a background.
    List<InlineSpan> cut(String text, TextStyle? style) {
      final List<InlineSpan> out = <InlineSpan>[];
      int from = 0;
      while (from < text.length) {
        final int at = offset + from;
        while (index < _matches.length && _matches[index].end <= at) {
          index++;
        }
        int to = text.length;
        TextStyle? segment = style;
        if (index < _matches.length) {
          final TextRange match = _matches[index];
          if (match.start <= at) {
            to = (match.end - offset).clamp(from + 1, text.length);
            segment = (style ?? const TextStyle()).copyWith(
              backgroundColor: index == _currentMatch
                  ? currentColor
                  : matchColor,
            );
          } else if (match.start - offset < text.length) {
            to = match.start - offset;
          }
        }
        out.add(TextSpan(text: text.substring(from, to), style: segment));
        from = to;
      }
      offset += text.length;
      return out;
    }

    TextSpan walk(TextSpan span) {
      final List<InlineSpan> children = <InlineSpan>[];
      final String? own = span.text;
      if (own != null && own.isNotEmpty) children.addAll(cut(own, null));
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        if (child is TextSpan) {
          children.add(walk(child));
        } else {
          offset++;
          children.add(child);
        }
      }
      return TextSpan(style: span.style, children: children);
    }

    return walk(root);
  }

  @override
  void onTabKeyAction() {
    if (popupController.shouldShow) {
      super.onTabKeyAction();
      return;
    }
    if (!selection.isValid) return;
    final bool multiline =
        !selection.isCollapsed &&
        text.substring(selection.start, selection.end).contains('\n');
    if (multiline || (selection.isCollapsed && !indent.useTabs)) {
      indentSelection();
      return;
    }
    insertStr(indent.unit);
  }

  @override
  void indentSelection() {
    if (!selection.isValid) return;
    if (selection.isCollapsed) {
      if (indent.useTabs) {
        insertStr('\t');
        return;
      }
      // To the next multiple of the indent width, as editors do.
      final String shown = text;
      final int at = selection.start.clamp(0, shown.length);
      final int lineStart = at == 0 ? 0 : shown.lastIndexOf('\n', at - 1) + 1;
      insertStr(' ' * (indent.width - (at - lineStart) % indent.width));
      return;
    }
    final String unit = indent.unit;
    modifySelectedLines((String line) => line == '\n' ? line : '$unit$line');
  }

  @override
  void outdentSelection() {
    if (!selection.isValid) return;
    modifySelectedLines((String line) {
      if (line == '\n') return line;
      if (line.startsWith('\t')) return line.substring(1);
      int spaces = 0;
      while (spaces < indent.width &&
          spaces < line.length &&
          line.codeUnitAt(spaces) == 0x20) {
        spaces++;
      }
      return line.substring(spaces);
    });
  }
}
