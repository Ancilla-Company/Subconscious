import 'package:flutter/services.dart';

import 'indent_style.dart';

/// Line editing commands of the code editor, as pure functions of the text
/// and selection, so each can be tested without a widget.
///
/// They follow what most code editors do (VS Code's keys are the model): a new
/// line keeps the indentation, a line can be moved, copied or deleted whole.
/// None of them touches text it was not asked to.
abstract final class CodeCommands {
  static const String _closers = '}])';
  static const String _openers = '{[(';

  /// The text of the line that holds [offset], without its line break.
  static ({int start, int end}) lineAt(String text, int offset) {
    final int at = offset.clamp(0, text.length);
    final int start = at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1;
    final int newline = text.indexOf('\n', at);
    return (start: start, end: newline < 0 ? text.length : newline);
  }

  /// The lines a selection touches: from the start of the first to the end of
  /// the last. A selection that ends right at the start of a line does not
  /// touch that line, as in most editors.
  static ({int start, int end}) linesOf(String text, TextSelection selection) {
    final int from = selection.start.clamp(0, text.length);
    int to = selection.end.clamp(0, text.length);
    if (to > from && to > 0 && text.codeUnitAt(to - 1) == 0x0A) to--;
    return (start: lineAt(text, from).start, end: lineAt(text, to).end);
  }

  static int _leadingWhitespace(String line) {
    int end = 0;
    while (end < line.length &&
        (line.codeUnitAt(end) == 0x20 || line.codeUnitAt(end) == 0x09)) {
      end++;
    }
    return end;
  }

  /// The Enter key. The new line starts at the indentation of the line it
  /// came from, one level deeper after an opening bracket (and after a colon
  /// when [indentAfterColon], for Python and YAML). Between a bracket and its
  /// closing bracket the closing one moves to a line of its own, so
  /// `{|}` becomes three lines with the caret on the middle one. Pressing
  /// Enter on a line that holds only indentation clears that indentation
  /// instead of leaving trailing spaces behind.
  static TextEditingValue enter(
    TextEditingValue value, {
    required IndentStyle indent,
    bool indentAfterColon = true,
    bool smartIndent = true,
  }) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid) return value;
    final int start = selection.start.clamp(0, text.length);
    final int end = selection.end.clamp(start, text.length);
    final int lineStart = lineAt(text, start).start;
    final String before = text.substring(lineStart, start);
    final int ws = _leadingWhitespace(before);
    final String leading = before.substring(0, ws);
    final String trimmed = before.trimRight();
    final String last = trimmed.isEmpty ? '' : trimmed[trimmed.length - 1];
    final bool opens =
        smartIndent &&
        ((last.isNotEmpty && _openers.contains(last)) ||
            (indentAfterColon && last == ':'));
    final String after = text.substring(end, lineAt(text, end).end);

    TextEditingValue result(
      String replacement,
      int caretInReplacement,
      int from,
      int to,
    ) => TextEditingValue(
      text: text.replaceRange(from, to, replacement),
      selection: TextSelection.collapsed(offset: from + caretInReplacement),
    );

    // Enter on a line of only indentation: keep the indent for the new line
    // but do not leave the old line full of spaces.
    if (ws == before.length && ws > 0 && after.trim().isEmpty) {
      final String keep = '\n$leading';
      return result(keep, keep.length, lineStart, end);
    }

    final String closer = after.trimLeft().isEmpty ? '' : after.trimLeft()[0];
    if (smartIndent &&
        last.isNotEmpty &&
        _openers.contains(last) &&
        closer.isNotEmpty &&
        _closers.indexOf(closer) == _openers.indexOf(last)) {
      final int gap = after.length - after.trimLeft().length;
      final String body = '\n$leading${indent.unit}';
      return result('$body\n$leading', body.length, start, end + gap);
    }

    final String inserted = '\n$leading${opens ? indent.unit : ''}';
    return result(inserted, inserted.length, start, end);
  }

  /// Moves the selected lines one line up or down, keeping the selection on
  /// them. Null at the edge of the text.
  static TextEditingValue? moveLines(
    TextEditingValue value, {
    required bool up,
  }) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid) return null;
    final ({int start, int end}) block = linesOf(text, selection);
    final int a = block.start;
    final int b = block.end;
    if (up) {
      if (a == 0) return null;
      final int previousStart = lineAt(text, a - 1).start;
      final String previous = text.substring(previousStart, a - 1);
      final String moved = text.substring(a, b);
      final int shift = previous.length + 1;
      return TextEditingValue(
        text: text.replaceRange(previousStart, b, '$moved\n$previous'),
        selection: TextSelection(
          baseOffset: selection.baseOffset - shift,
          extentOffset: selection.extentOffset - shift,
        ),
      );
    }
    if (b >= text.length) return null;
    final int nextEnd = lineAt(text, b + 1).end;
    final String next = text.substring(b + 1, nextEnd);
    final String moved = text.substring(a, b);
    final int shift = next.length + 1;
    return TextEditingValue(
      text: text.replaceRange(a, nextEnd, '$next\n$moved'),
      selection: TextSelection(
        baseOffset: selection.baseOffset + shift,
        extentOffset: selection.extentOffset + shift,
      ),
    );
  }

  /// Copies the selected lines above or below themselves. The selection stays
  /// on the original when copying up and moves to the copy when copying down.
  static TextEditingValue? copyLines(
    TextEditingValue value, {
    required bool up,
  }) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid) return null;
    final ({int start, int end}) block = linesOf(text, selection);
    final String lines = text.substring(block.start, block.end);
    if (up) {
      return TextEditingValue(
        text: text.replaceRange(block.start, block.start, '$lines\n'),
        selection: selection,
      );
    }
    final int shift = lines.length + 1;
    return TextEditingValue(
      text: text.replaceRange(block.end, block.end, '\n$lines'),
      selection: TextSelection(
        baseOffset: selection.baseOffset + shift,
        extentOffset: selection.extentOffset + shift,
      ),
    );
  }

  /// Deletes the selected lines, with their line break.
  static TextEditingValue? deleteLines(TextEditingValue value) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid || text.isEmpty) return null;
    final ({int start, int end}) block = linesOf(text, selection);
    int from = block.start;
    int to = block.end;
    if (to < text.length) {
      to++;
    } else if (from > 0) {
      from--;
    }
    final String result = text.replaceRange(from, to, '');
    return TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: from.clamp(0, result.length)),
    );
  }

  /// Opens an empty line below (or above) the caret's line, at the same
  /// indentation, and puts the caret on it. [indent] adds a level after an
  /// opening bracket, as Enter does.
  static TextEditingValue? insertLine(
    TextEditingValue value, {
    required bool above,
    required IndentStyle indent,
    bool indentAfterColon = true,
    bool smartIndent = true,
  }) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid) return null;
    final ({int start, int end}) line = lineAt(text, selection.end);
    final String content = text.substring(line.start, line.end);
    final String leading = content.substring(0, _leadingWhitespace(content));
    if (above) {
      return TextEditingValue(
        text: text.replaceRange(line.start, line.start, '$leading\n'),
        selection: TextSelection.collapsed(offset: line.start + leading.length),
      );
    }
    final String trimmed = content.trimRight();
    final String last = trimmed.isEmpty ? '' : trimmed[trimmed.length - 1];
    final bool opens =
        smartIndent &&
        ((last.isNotEmpty && _openers.contains(last)) ||
            (indentAfterColon && last == ':'));
    final String inserted = '\n$leading${opens ? indent.unit : ''}';
    return TextEditingValue(
      text: text.replaceRange(line.end, line.end, inserted),
      selection: TextSelection.collapsed(offset: line.end + inserted.length),
    );
  }

  /// Selects the whole line of the caret, with its line break. Repeating it
  /// adds the next line.
  static TextEditingValue? selectLine(TextEditingValue value) {
    final String text = value.text;
    final TextSelection selection = value.selection;
    if (!selection.isValid) return null;
    final ({int start, int end}) block = linesOf(text, selection);
    int end = block.end < text.length ? block.end + 1 : block.end;
    if (selection.start == block.start && selection.end == end) {
      if (end >= text.length) return null;
      end = lineAt(text, end).end;
      end = end < text.length ? end + 1 : end;
    }
    return value.copyWith(
      selection: TextSelection(baseOffset: block.start, extentOffset: end),
    );
  }

  /// The 1-based line number of [offset].
  static int lineNumberAt(String text, int offset) {
    int line = 1;
    final int stop = offset.clamp(0, text.length);
    for (int index = text.indexOf('\n'); index >= 0 && index < stop;) {
      line++;
      index = text.indexOf('\n', index + 1);
    }
    return line;
  }

  /// The offset where 1-based [line] starts, clamped to the text.
  static int offsetOfLine(String text, int line) {
    int offset = 0;
    for (int current = 1; current < line; current++) {
      final int newline = text.indexOf('\n', offset);
      if (newline < 0) return offset;
      offset = newline + 1;
    }
    return offset;
  }

  /// The longest line of [text], which sets the width of an editor that does
  /// not wrap.
  static String longestLine(String text) {
    String longest = '';
    int from = 0;
    while (from <= text.length) {
      final int newline = text.indexOf('\n', from);
      final int end = newline < 0 ? text.length : newline;
      if (end - from > longest.length) longest = text.substring(from, end);
      if (newline < 0) break;
      from = newline + 1;
    }
    return longest;
  }

  /// Start offset of every line in [text].
  static List<int> lineStarts(String text) {
    final List<int> starts = <int>[0];
    for (int index = text.indexOf('\n'); index >= 0;) {
      starts.add(index + 1);
      index = text.indexOf('\n', index + 1);
    }
    return starts;
  }
}
