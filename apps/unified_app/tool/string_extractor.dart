/// Finds the translatable texts declared in Dart source: every
/// `tr('key', 'English default')`, `context.tr(...)` and `trs(...)` call.
///
/// The default must be plain string literals (adjacent literals are joined, no
/// `$` interpolation: use `{placeholders}` and `args:`), so the English file
/// can be generated from the code.
library;

/// One declared text.
class DeclaredString {
  const DeclaredString(this.key, this.english, this.file, this.line);
  final String key;
  final String english;
  final String file;
  final int line;
}

/// A call that could not be read (a non-literal key or default).
class BadDeclaration {
  const BadDeclaration(this.file, this.line, this.reason);
  final String file;
  final int line;
  final String reason;
  @override
  String toString() => '$file:$line: $reason';
}

class ExtractionResult {
  final List<DeclaredString> strings = <DeclaredString>[];
  final List<BadDeclaration> problems = <BadDeclaration>[];
}

final RegExp _call = RegExp(r'(?<![A-Za-z0-9_$])trs?\s*\(');

/// Reads every declaration in [source] (the text of [file]) into [into].
void extractFrom(String file, String source, ExtractionResult into) {
  for (final RegExpMatch match in _call.allMatches(source)) {
    // A method or function that merely ends in tr( is not matched (see the
    // look-behind); a declaration `String tr(` is skipped below.
    final int lineStart = source.lastIndexOf('\n', match.start) + 1;
    final String before = source.substring(lineStart, match.start);
    if (RegExp(r'\b(String|Widget|void|static|extension)\s+$').hasMatch(before)) {
      continue;
    }
    if (before.trimLeft().startsWith('//')) continue;
    final int line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
    int at = match.end;
    final _Literal? key = _readLiteral(source, at);
    if (key == null) {
      into.problems.add(BadDeclaration(file, line, 'the key is not a string literal'));
      continue;
    }
    at = _skipSpace(source, key.end);
    if (at >= source.length || source[at] != ',') {
      into.problems.add(BadDeclaration(file, line, 'no English default after the key'));
      continue;
    }
    final _Literal? english = _readLiteral(source, at + 1);
    if (english == null) {
      into.problems.add(
        BadDeclaration(file, line, '"${key.value}": the default is not a plain string literal'),
      );
      continue;
    }
    into.strings.add(DeclaredString(key.value, english.value, file, line));
  }
}

int _skipSpace(String s, int i) {
  while (i < s.length) {
    final String c = s[i];
    if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
      i++;
    } else if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
    } else {
      break;
    }
  }
  return i;
}

class _Literal {
  const _Literal(this.value, this.end);
  final String value;
  final int end;
}

/// Reads one or more adjacent quoted literals starting at [from].
_Literal? _readLiteral(String s, int from) {
  int i = _skipSpace(s, from);
  final StringBuffer out = StringBuffer();
  bool any = false;
  while (i < s.length && (s[i] == "'" || s[i] == '"')) {
    final String quote = s[i];
    i++;
    while (true) {
      if (i >= s.length) return null;
      final String c = s[i];
      if (c == quote) {
        i++;
        break;
      }
      if (c == r'$') return null; // interpolation
      if (c == '\n') return null;
      if (c == r'\') {
        if (i + 1 >= s.length) return null;
        final String n = s[i + 1];
        switch (n) {
          case 'n':
            out.write('\n');
          case 't':
            out.write('\t');
          case 'u':
            // \uXXXX
            if (i + 6 > s.length) return null;
            final int? code = int.tryParse(s.substring(i + 2, i + 6), radix: 16);
            if (code == null) return null;
            out.writeCharCode(code);
            i += 4;
          default:
            out.write(n); // \' \" \\ \$
        }
        i += 2;
        continue;
      }
      out.write(c);
      i++;
    }
    any = true;
    i = _skipSpace(s, i);
  }
  return any ? _Literal(out.toString(), i) : null;
}
