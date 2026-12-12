import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'editor_announce.dart';

/// Where [offset] sits in [text]: 1-based line and column, and the line count.
({int line, int column, int lines}) caretPosition(String text, int offset) {
  final int at = offset.clamp(0, text.length);
  int line = 1;
  int lineStart = 0;
  for (int i = 0; i < at; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      line++;
      lineStart = i + 1;
    }
  }
  int lines = line;
  for (int i = at; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) lines++;
  }
  return (line: line, column: at - lineStart + 1, lines: lines);
}

/// "Line 3, column 12 of 40 lines", what the announce-position shortcut says.
String describeCaret(String text, int offset) {
  final ({int line, int column, int lines}) p = caretPosition(text, offset);
  final Map<String, Object?> args = <String, Object?>{
    'line': p.line,
    'column': p.column,
    'count': p.lines,
  };
  return p.lines == 1
      ? trs(
          'editor.caret.oneLine',
          'Line {line}, column {column} of {count} line',
          args: args,
        )
      : trs(
          'editor.caret.manyLines',
          'Line {line}, column {column} of {count} lines',
          args: args,
        );
}

/// Tells a screen reader which line the caret moved to, about 400 ms after it
/// settles and only when the line changed, so typing along a line is silent.
final class CursorAnnouncer {
  CursorAnnouncer({this.delay = const Duration(milliseconds: 400)});

  final Duration delay;
  Timer? _timer;
  int _line = -1;

  /// Call on every caret or text change.
  void caretMoved(BuildContext context, String text, int offset) {
    final int line = caretPosition(text, offset).line;
    if (_line == -1) {
      // The first report only records where the caret starts.
      _line = line;
      return;
    }
    if (line == _line) return;
    _line = line;
    _timer?.cancel();
    _timer = Timer(delay, () {
      if (!context.mounted) return;
      announceToScreenReader(context, describeCaret(text, offset));
    });
  }

  /// The shortcut: say the position now.
  void announceNow(BuildContext context, String text, int offset) {
    _timer?.cancel();
    announceToScreenReader(context, describeCaret(text, offset));
  }

  void dispose() => _timer?.cancel();
}
