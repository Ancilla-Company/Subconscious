import 'package:flutter/painting.dart';

/// A GitHub-style pipe table found in markdown source.
///
/// Only the structure is recorded; the text is never altered. [lines] are the
/// source lines of the table in order: the header, the delimiter row, then the
/// body rows.
final class MdTable {
  const MdTable({
    required this.start,
    required this.end,
    required this.lines,
    required this.lineEnds,
    required this.cells,
    required this.alignments,
  });

  /// Offset of the first character of the header line.
  final int start;

  /// Offset just past the last row's text, before its line break.
  final int end;

  /// Each line's `[start, end)` without its line break.
  final List<TextRange> lines;

  /// Where each line's span including its line break ends. The last entry
  /// equals [end], because the break after the table belongs to what follows.
  final List<int> lineEnds;

  /// The cell text of the header followed by each body row, so
  /// `cells[0]` is the header and the delimiter row is not included.
  final List<List<String>> cells;

  /// One alignment per column.
  final List<TextAlign> alignments;

  int get columns => alignments.length;

  /// The index in [lines] of rendered row [row] (the delimiter is skipped).
  int lineOfRow(int row) => row == 0 ? 0 : row + 1;

  /// The rendered row that source [line] belongs to, or -1 for the delimiter.
  int rowOfLine(int line) => line == 1 ? -1 : (line == 0 ? 0 : line - 1);
}

/// Finds the pipe tables in [text], skipping code fences, block quotes and
/// indented blocks, which the editor keeps as plain source.
List<MdTable> findMarkdownTables(String text) {
  if (!text.contains('|')) return const <MdTable>[];
  final List<TextRange> lines = <TextRange>[];
  int position = 0;
  final int length = text.length;
  while (position <= length) {
    final int newline = text.indexOf('\n', position);
    int end = newline < 0 ? length : newline;
    if (end > position && text.codeUnitAt(end - 1) == 0x0D) end--;
    lines.add(TextRange(start: position, end: end));
    if (newline < 0) break;
    position = newline + 1;
  }

  final List<MdTable> tables = <MdTable>[];
  int fenceUnit = 0;
  int fenceLength = 0;
  int index = 0;
  while (index < lines.length) {
    final TextRange line = lines[index];
    final String source = text.substring(line.start, line.end);
    final _Fence? fence = _fenceOf(source);
    if (fenceUnit != 0) {
      if (fence != null &&
          fence.unit == fenceUnit &&
          fence.length >= fenceLength &&
          fence.closing) {
        fenceUnit = 0;
      }
      index++;
      continue;
    }
    if (fence != null) {
      fenceUnit = fence.unit;
      fenceLength = fence.length;
      index++;
      continue;
    }
    final MdTable? table = index + 1 < lines.length
        ? _tableAt(text, lines, index)
        : null;
    if (table == null) {
      index++;
      continue;
    }
    tables.add(table);
    index += table.lines.length;
  }
  return tables;
}

final class _Fence {
  const _Fence(this.unit, this.length, this.closing);

  final int unit;
  final int length;

  /// True when nothing but spaces follows the fence characters.
  final bool closing;
}

_Fence? _fenceOf(String line) {
  int cursor = 0;
  while (cursor < line.length &&
      cursor < 3 &&
      line.codeUnitAt(cursor) == 0x20) {
    cursor++;
  }
  if (cursor >= line.length) return null;
  final int unit = line.codeUnitAt(cursor);
  if (unit != 0x60 && unit != 0x7E) return null;
  int count = 0;
  while (cursor + count < line.length &&
      line.codeUnitAt(cursor + count) == unit) {
    count++;
  }
  if (count < 3) return null;
  final String rest = line.substring(cursor + count);
  return _Fence(unit, count, rest.trim().isEmpty);
}

/// Whether [line] could be part of a table: at most three spaces of indent,
/// not a block quote, and containing a pipe.
bool _tableCandidate(String line) {
  int cursor = 0;
  while (cursor < line.length && line.codeUnitAt(cursor) == 0x20) {
    cursor++;
  }
  if (cursor > 3 || cursor >= line.length) return false;
  if (line.codeUnitAt(cursor) == 0x3E) return false;
  return line.contains('|');
}

MdTable? _tableAt(String text, List<TextRange> lines, int first) {
  final String header = text.substring(lines[first].start, lines[first].end);
  final String delimiter = text.substring(
    lines[first + 1].start,
    lines[first + 1].end,
  );
  if (!_tableCandidate(header) || !_tableCandidate(delimiter)) return null;
  final List<String> headerCells = splitTableRow(header);
  final List<String> delimiterCells = splitTableRow(delimiter);
  if (headerCells.isEmpty || headerCells.length != delimiterCells.length) {
    return null;
  }
  final List<TextAlign> alignments = <TextAlign>[];
  for (final String cell in delimiterCells) {
    final String trimmed = cell.trim();
    if (!RegExp(r'^:?-+:?$').hasMatch(trimmed)) return null;
    final bool left = trimmed.startsWith(':');
    final bool right = trimmed.endsWith(':');
    alignments.add(
      left && right
          ? TextAlign.center
          : right
          ? TextAlign.right
          : TextAlign.left,
    );
  }

  final List<TextRange> tableLines = <TextRange>[
    lines[first],
    lines[first + 1],
  ];
  final List<List<String>> cells = <List<String>>[headerCells];
  int next = first + 2;
  while (next < lines.length) {
    final String row = text.substring(lines[next].start, lines[next].end);
    if (row.trim().isEmpty || !_tableCandidate(row)) break;
    // Rows are padded or trimmed to the header's width, as GitHub does.
    final List<String> rowCells = splitTableRow(row);
    while (rowCells.length < headerCells.length) {
      rowCells.add('');
    }
    cells.add(rowCells.sublist(0, headerCells.length));
    tableLines.add(lines[next]);
    next++;
  }
  final List<int> lineEnds = <int>[
    for (int i = 0; i < tableLines.length; i++)
      i == tableLines.length - 1
          ? tableLines[i].end
          : lines[first + i + 1].start,
  ];
  return MdTable(
    start: tableLines.first.start,
    end: tableLines.last.end,
    lines: tableLines,
    lineEnds: lineEnds,
    cells: cells,
    alignments: alignments,
  );
}

/// Splits one table row into its cells. An escaped pipe (`\|`) stays in the
/// cell as a plain pipe, and the optional outer pipes are dropped.
List<String> splitTableRow(String line) {
  String row = line.trim();
  if (row.startsWith('|')) row = row.substring(1);
  if (row.endsWith('|') && !row.endsWith(r'\|')) {
    row = row.substring(0, row.length - 1);
  }
  final List<String> cells = <String>[];
  final StringBuffer current = StringBuffer();
  for (int index = 0; index < row.length; index++) {
    final String char = row[index];
    if (char == r'\' && index + 1 < row.length && row[index + 1] == '|') {
      current.write('|');
      index++;
    } else if (char == '|') {
      cells.add(current.toString().trim());
      current.clear();
    } else {
      current.write(char);
    }
  }
  cells.add(current.toString().trim());
  return cells;
}
