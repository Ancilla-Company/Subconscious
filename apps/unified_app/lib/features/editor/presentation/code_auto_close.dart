import 'package:flutter/services.dart';

/// Which brackets and quotes a language closes for you, and the rules for when.
///
/// The rules follow VS Code's defaults:
///
/// * An opening bracket or quote adds its partner when the caret sits before
///   whitespace, the end of the text or one of `; : . , = ) ] } >`. A quote is
///   also left alone after a letter or digit (so `don't` stays as typed) and
///   inside a string (so the quote that ends a string is just typed).
/// * Typing the closing character right before the same character steps over
///   it instead of adding another.
/// * With text selected, an opening bracket or quote wraps the selection.
/// * Backspace between an empty pair removes both.
///
/// Languages decide which pairs apply, as in VS Code: JSON has no single
/// quotes, Rust none either (they mark lifetimes), plain text and markdown
/// close nothing.
final class AutoClose {
  const AutoClose({required this.brackets, required this.quotes});

  /// No auto closing at all.
  static const AutoClose none = AutoClose(
    brackets: <String, String>{},
    quotes: <String>{},
  );

  static const Map<String, String> _allBrackets = <String, String>{
    '(': ')',
    '[': ']',
    '{': '}',
  };

  /// Opening bracket to closing bracket.
  final Map<String, String> brackets;

  /// Quote characters, which close with themselves.
  final Set<String> quotes;

  bool get isEmpty => brackets.isEmpty && quotes.isEmpty;

  /// The pairs for the file at [path], chosen by its extension.
  static AutoClose forPath(String path) {
    final String lower = path.toLowerCase();
    final int dot = lower.lastIndexOf('.');
    final String extension = dot < 0 ? '' : lower.substring(dot + 1);
    switch (extension) {
      case '' || 'txt' || 'md' || 'markdown' || 'log' || 'csv' || 'tsv':
        return none;
      case 'json' || 'jsonc':
        return const AutoClose(
          brackets: <String, String>{'[': ']', '{': '}'},
          quotes: <String>{'"'},
        );
      case 'rs':
        return const AutoClose(brackets: _allBrackets, quotes: <String>{'"'});
      case 'js' ||
          'jsx' ||
          'mjs' ||
          'cjs' ||
          'ts' ||
          'tsx' ||
          'go' ||
          'sh' ||
          'bash' ||
          'zsh':
        return const AutoClose(
          brackets: _allBrackets,
          quotes: <String>{'"', "'", '`'},
        );
      case 'xml' || 'html' || 'htm' || 'svg':
        return const AutoClose(
          brackets: _allBrackets,
          quotes: <String>{'"', "'"},
        );
      default:
        return const AutoClose(
          brackets: _allBrackets,
          quotes: <String>{'"', "'"},
        );
    }
  }

  /// The closing character for [open], or null if it opens nothing here.
  String? closerFor(String open) =>
      brackets[open] ?? (quotes.contains(open) ? open : null);

  bool _isCloser(String char) =>
      brackets.containsValue(char) || quotes.contains(char);

  static final RegExp _word = RegExp(r'[A-Za-z0-9_]');

  /// Characters a pair may be closed in front of.
  static const String _closeBefore = ';:.,=)]}> \t\n';

  static bool _closesBefore(String text, int offset) =>
      offset >= text.length || _closeBefore.contains(text[offset]);

  /// Whether the caret at [offset] is inside a string of [quote]: an odd
  /// number of that quote earlier on the line.
  static bool _insideString(String text, int offset, String quote) {
    final int start = offset == 0 ? 0 : text.lastIndexOf('\n', offset - 1) + 1;
    int count = 0;
    for (int i = start; i < offset; i++) {
      if (text[i] == quote && (i == start || text[i - 1] != r'\')) count++;
    }
    return count.isOdd;
  }

  /// How many more [open] than [close] there are before [offset].
  static int _unclosed(String text, int offset, String open, String close) {
    int balance = 0;
    for (int i = 0; i < offset; i++) {
      if (text[i] == open) {
        balance++;
      } else if (text[i] == close) {
        balance--;
      }
    }
    return balance;
  }

  /// What typing one character does, as a replacement for the edit the field
  /// made, or null to leave the edit as it is.
  TextEditingValue? afterTyping(
    TextEditingValue before,
    TextEditingValue after,
  ) {
    if (isEmpty) return null;
    final TextSelection selection = before.selection;
    if (!selection.isValid ||
        (after.composing.isValid && !after.composing.isCollapsed)) {
      return null;
    }
    final String text = before.text;
    final int start = selection.start;
    final int end = selection.end;
    if (after.text.length != text.length - (end - start) + 1) return null;
    final String typed = after.text.substring(start, start + 1);
    if (after.text != text.replaceRange(start, end, typed)) return null;

    if (start != end) {
      // Wrap the selection, keeping it selected.
      final String? closer = closerFor(typed);
      if (closer == null) return null;
      final String selected = text.substring(start, end);
      return TextEditingValue(
        text: text.replaceRange(start, end, '$typed$selected$closer'),
        selection: TextSelection(
          baseOffset: start + 1,
          extentOffset: start + 1 + selected.length,
        ),
      );
    }

    final String? next = start < text.length ? text[start] : null;
    // Step over a closing character that is already there.
    if (next == typed && _isCloser(typed)) {
      final bool quote = quotes.contains(typed);
      final bool owned = quote
          ? _insideString(text, start, typed)
          : _unclosed(
                  text,
                  start,
                  brackets.entries
                      .firstWhere(
                        (MapEntry<String, String> e) => e.value == typed,
                      )
                      .key,
                  typed,
                ) >
                0;
      if (owned) {
        return TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: start + 1),
        );
      }
    }

    final String? closer = closerFor(typed);
    if (closer == null || !_closesBefore(text, start)) return null;
    if (quotes.contains(typed)) {
      final String? previous = start > 0 ? text[start - 1] : null;
      if (previous != null && _word.hasMatch(previous)) return null;
      if (previous == typed) return null;
      if (_insideString(text, start, typed)) return null;
    }
    return TextEditingValue(
      text: text.replaceRange(start, start, '$typed$closer'),
      selection: TextSelection.collapsed(offset: start + 1),
    );
  }

  /// Backspace with the caret between an empty pair removes the pair. Null
  /// when the caret is not between one.
  TextEditingValue? afterBackspace(TextEditingValue value) {
    final TextSelection selection = value.selection;
    if (isEmpty || !selection.isValid || !selection.isCollapsed) return null;
    final String text = value.text;
    final int at = selection.start;
    if (at == 0 || at >= text.length) return null;
    final String? closer = closerFor(text[at - 1]);
    if (closer == null || text[at] != closer) return null;
    return TextEditingValue(
      text: text.replaceRange(at - 1, at + 1, ''),
      selection: TextSelection.collapsed(offset: at - 1),
    );
  }
}

/// Applies [AutoClose] to what the user types in a text field.
///
/// A formatter sees every edit the field makes, including those from an input
/// method on a phone, so the rules hold wherever the keys come from.
final class AutoCloseFormatter extends TextInputFormatter {
  const AutoCloseFormatter(this.rules);

  final AutoClose rules;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => rules.afterTyping(oldValue, newValue) ?? newValue;
}
