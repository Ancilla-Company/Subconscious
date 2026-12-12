import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../editor_text_controller.dart';
import 'markdown_preview.dart';
import 'markdown_tables.dart';

/// Finds the render object that lays out the editor's text.
typedef EditableLocator = RenderEditable? Function();

/// Draws markdown tables as grids over the editor's text.
///
/// The text of a table that is not being edited is made transparent and given
/// the exact line heights of the grid (see [MarkdownTextController]), so the
/// text field keeps every character, offset and the caret where they are while
/// this overlay paints the table on top. Clicking a grid puts the caret in
/// that row, which reveals the source for editing.
///
/// Only the grids take pointer events; everywhere else the text field below
/// receives them.
final class MarkdownTableOverlay extends StatefulWidget {
  const MarkdownTableOverlay({
    required this.controller,
    required this.scroll,
    required this.locateEditable,
    required this.onActivate,
    super.key,
  });

  final MarkdownTextController controller;
  final ScrollController scroll;
  final EditableLocator locateEditable;

  /// Called with the offset to put the caret at when a grid is clicked.
  final ValueChanged<int> onActivate;

  @override
  State<MarkdownTableOverlay> createState() => _MarkdownTableOverlayState();
}

/// Where a table sits in the editor, measured from the laid-out text.
final class _Placed {
  const _Placed({
    required this.start,
    required this.end,
    required this.top,
    required this.left,
    required this.width,
    required this.heights,
  });

  final int start;
  final int end;

  /// Distance from the top of the overlay to the table, at scroll offset 0.
  final double top;
  final double left;
  final double width;

  /// The height of each source line of the table.
  final List<double> heights;

  double get height => heights.fold(0, (double sum, double h) => sum + h);

  bool sameAs(_Placed other) {
    if (start != other.start ||
        end != other.end ||
        (top - other.top).abs() > 0.01 ||
        (left - other.left).abs() > 0.01 ||
        (width - other.width).abs() > 0.01 ||
        heights.length != other.heights.length) {
      return false;
    }
    for (int i = 0; i < heights.length; i++) {
      if ((heights[i] - other.heights[i]).abs() > 0.01) return false;
    }
    return true;
  }
}

final class _MarkdownTableOverlayState extends State<MarkdownTableOverlay> {
  List<_Placed> _placed = const <_Placed>[];
  bool _scheduled = false;
  Size? _lastSize;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_schedule);
    widget.scroll.addListener(_onScroll);
    _schedule();
  }

  @override
  void didUpdateWidget(covariant MarkdownTableOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_schedule);
      widget.controller.addListener(_schedule);
    }
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_onScroll);
      widget.scroll.addListener(_onScroll);
    }
    _schedule();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_schedule);
    widget.scroll.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (mounted && _placed.isNotEmpty) setState(() {});
  }

  /// Measures after the next layout, because that is when the text field has
  /// the positions of the lines.
  void _schedule() {
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _scheduled = false;
      if (mounted) _measure();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _measure() {
    final RenderEditable? editable = widget.locateEditable();
    final RenderObject? self = context.findRenderObject();
    final List<_Placed> next = <_Placed>[];
    if (editable != null &&
        editable.attached &&
        editable.hasSize &&
        self is RenderBox &&
        self.attached &&
        self.hasSize) {
      final Offset origin = editable.localToGlobal(Offset.zero, ancestor: self);
      final double scrolled = editable.offset.pixels;
      final MarkdownTextController controller = widget.controller;
      for (final MdTable table in controller.tables) {
        if (controller.isTableRevealed(table)) continue;
        final List<double> tops = <double>[];
        double bottom = 0;
        for (final TextRange line in table.lines) {
          final List<TextBox> boxes = editable.getBoxesForSelection(
            TextSelection(baseOffset: line.start, extentOffset: line.end),
          );
          if (boxes.isEmpty) break;
          double low = double.infinity;
          double high = double.negativeInfinity;
          for (final TextBox box in boxes) {
            low = math.min(low, box.top);
            high = math.max(high, box.bottom);
          }
          tops.add(low);
          bottom = high;
        }
        if (tops.length != table.lines.length) continue;
        final List<double> heights = <double>[
          for (int i = 0; i < tops.length; i++)
            (i + 1 < tops.length ? tops[i + 1] : bottom) - tops[i],
        ];
        next.add(
          _Placed(
            start: table.start,
            end: table.end,
            top: tops.first + scrolled + origin.dy,
            left: origin.dx,
            width: editable.size.width,
            heights: heights,
          ),
        );
      }
    }
    bool same = next.length == _placed.length;
    if (same) {
      for (int i = 0; i < next.length; i++) {
        if (!next[i].sameAs(_placed[i])) {
          same = false;
          break;
        }
      }
    }
    if (!same) setState(() => _placed = next);
  }

  void _activate(MdTable table, double dy, List<double> heights) {
    double edge = 0;
    int line = table.lines.length - 1;
    for (int i = 0; i < heights.length; i++) {
      edge += heights[i];
      if (dy < edge) {
        line = i;
        break;
      }
    }
    widget.onActivate(table.lines[line].end);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (_lastSize != constraints.biggest) {
          _lastSize = constraints.biggest;
          _schedule();
        }
        final MarkdownTextController controller = widget.controller;
        final double scroll = widget.scroll.hasClients
            ? widget.scroll.offset
            : 0;
        final List<Widget> grids = <Widget>[];
        // A measurement is one frame behind an edit, so a grid is only drawn
        // for a table that is still there and still not being edited.
        for (final MdTable table in controller.tables) {
          if (controller.isTableRevealed(table)) continue;
          final _Placed? placed = _placed
              .where(
                (_Placed p) => p.start == table.start && p.end == table.end,
              )
              .firstOrNull;
          if (placed == null) continue;
          final double top = placed.top - scroll;
          if (top + placed.height < 0 || top > constraints.maxHeight) continue;
          grids.add(
            Positioned(
              left: placed.left,
              top: top,
              width: placed.width,
              height: placed.height,
              child: _TableGrid(
                key: ValueKey<int>(table.start),
                table: table,
                heights: placed.heights,
                onPointerDown: (double dy) =>
                    _activate(table, dy, placed.heights),
                onScroll: (double delta) {
                  final ScrollPosition position = widget.scroll.position;
                  position.jumpTo(
                    (position.pixels + delta).clamp(
                      position.minScrollExtent,
                      position.maxScrollExtent,
                    ),
                  );
                },
              ),
            ),
          );
        }
        return ClipRect(child: Stack(children: grids));
      },
    );
  }
}

/// One table drawn as a grid, with every row exactly as tall as its source
/// line so it covers that line.
final class _TableGrid extends StatelessWidget {
  const _TableGrid({
    required this.table,
    required this.heights,
    required this.onPointerDown,
    required this.onScroll,
    super.key,
  });

  final MdTable table;
  final List<double> heights;
  final ValueChanged<double> onPointerDown;
  final ValueChanged<double> onScroll;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final TextStyle body = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(fontSize: 14, height: 1.2, color: colors.onSurface);
    final BorderSide rule = BorderSide(color: colors.outlineVariant);

    final List<TableRow> rows = <TableRow>[];
    for (int line = 0; line < table.lines.length; line++) {
      final int row = table.rowOfLine(line);
      // The delimiter line has no cells of its own. Its space goes to the
      // header, which is drawn that much taller, so the grid still covers
      // every source line.
      if (row < 0) continue;
      final bool header = row == 0;
      final double height = header ? heights[0] + heights[1] : heights[line];
      final TextStyle style = header
          ? body.copyWith(fontWeight: FontWeight.w700)
          : body;
      rows.add(
        TableRow(
          decoration: header
              ? BoxDecoration(color: colors.surfaceContainerLow)
              : null,
          children: <Widget>[
            for (int c = 0; c < table.columns; c++)
              _cell(
                text: table.cells[row][c],
                align: table.alignments[c],
                style: style,
                theme: theme,
                height: height,
                border: Border(
                  right: c == table.columns - 1 ? BorderSide.none : rule,
                  bottom: header
                      ? BorderSide(color: colors.outline, width: 1.5)
                      : rule,
                ),
              ),
          ],
        ),
      );
    }

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (PointerDownEvent event) =>
          onPointerDown(event.localPosition.dy),
      onPointerSignal: (PointerSignalEvent event) {
        // The grid sits over the text field, which would otherwise not see
        // the wheel, so pass vertical scrolling on to it.
        if (event is! PointerScrollEvent) return;
        GestureBinding.instance.pointerSignalResolver.register(
          event,
          (PointerSignalEvent e) =>
              onScroll((e as PointerScrollEvent).scrollDelta.dy),
        );
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.text,
        child: ColoredBox(
          color: colors.surface,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Align(
              alignment: Alignment.topLeft,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: rule, left: rule),
                ),
                child: Table(
                  defaultColumnWidth: const MinColumnWidth(
                    MaxColumnWidth(
                      IntrinsicColumnWidth(),
                      FixedColumnWidth(48),
                    ),
                    FixedColumnWidth(360),
                  ),
                  children: rows,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _cell({
    required String text,
    required TextAlign align,
    required TextStyle style,
    required ThemeData theme,
    required double height,
    required Border border,
  }) {
    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(border: border),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Align(
            alignment: switch (align) {
              TextAlign.right => Alignment.centerRight,
              TextAlign.center => Alignment.center,
              _ => Alignment.centerLeft,
            },
            child: Text.rich(
              TextSpan(
                children: markdownInlineSpans(text, theme, base: style),
                style: style,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: align,
            ),
          ),
        ),
      ),
    );
  }
}
