import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'code_commands.dart';

/// The line number column of the code editor, with a fold handle on every
/// line that starts a block.
///
/// It is painted beside the text field from the field's own layout, so it
/// works the same with and without word wrap: a long line that wraps gets one
/// number, at its first row. Only the lines in view are measured, so the cost
/// does not grow with the file. The column is as wide as the largest line
/// number needs, and no wider.
final class CodeGutter extends StatelessWidget {
  const CodeGutter({
    required this.controller,
    required this.scroll,
    required this.findEditable,
    required this.style,
    this.onFoldCaret,
    super.key,
  });

  /// Folds or unfolds the block at the caret. Offered to screen readers as
  /// actions of the gutter, since its fold handles are painted, not widgets.
  final void Function({required bool fold})? onFoldCaret;

  static const double leftPadding = 16;
  static const double _gap = 8;
  static const double _foldWidth = 16;

  final CodeController controller;

  /// Repaints the column as the text scrolls.
  final Listenable scroll;

  /// The text field's render object, when it is built.
  final RenderEditable? Function() findEditable;

  /// The text style of the code; the numbers use its font and size.
  final TextStyle style;

  /// The width for line numbers of up to [digits] digits.
  static double widthFor(int digits, TextStyle style) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: '0' * digits, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final double numbers = painter.width;
    painter.dispose();
    return leftPadding + numbers + _gap + _foldWidth;
  }

  /// "12 lines" or "12 lines, 2 folded", for a screen reader.
  static String _linesValue(BuildContext context, int lines, int folded) {
    final Map<String, Object?> args = <String, Object?>{'n': lines};
    final String count = lines == 1
        ? context.tr('editor.gutter.oneLine', '{n} line', args: args)
        : context.tr('editor.gutter.manyLines', '{n} lines', args: args);
    if (folded == 0) return count;
    return context.tr(
      'editor.gutter.withFolded',
      '{lines}, {folded} folded',
      args: <String, Object?>{'lines': count, 'folded': folded},
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? child) {
        final int lines = controller.code.lines.length;
        final int digits = math.max(2, '$lines'.length);
        final _GutterModel model = _GutterModel(
          controller: controller,
          findEditable: findEditable,
          style: style.copyWith(
            color: colors.onSurface.withValues(alpha: 0.42),
          ),
          activeColor: colors.onSurface.withValues(alpha: 0.85),
          foldColor: colors.onSurface.withValues(alpha: 0.5),
        );
        final int folded = controller.code.foldedBlocks.length;
        final void Function({required bool fold})? onFold = onFoldCaret;
        return SizedBox(
          width: widthFor(digits, style),
          child: Semantics(
            container: true,
            label: context.tr('editor.gutter.label', 'Line numbers'),
            value: _linesValue(context, lines, folded),
            hint: context.tr(
              'editor.gutter.hint',
              'Ctrl+Shift+[ folds the block at the cursor, '
                  'Ctrl+Shift+] unfolds it',
            ),
            customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
              if (onFold != null) ...<CustomSemanticsAction, VoidCallback>{
                CustomSemanticsAction(
                  label: context.tr(
                    'editor.gutter.foldAction',
                    'Fold block at cursor',
                  ),
                ): () =>
                    onFold(fold: true),
                CustomSemanticsAction(
                  label: context.tr(
                    'editor.gutter.unfoldAction',
                    'Unfold block at cursor',
                  ),
                ): () => onFold(fold: false),
              },
            },
            child: ExcludeSemantics(child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (TapUpDetails details) => model.tap(
              details.localPosition,
              context.findRenderObject() as RenderBox?,
            ),
            child: MouseRegion(
              cursor: SystemMouseCursors.basic,
              child: Builder(
                builder: (BuildContext context) => CustomPaint(
                  size: Size.infinite,
                  painter: _GutterPainter(
                    model: model,
                    repaint: Listenable.merge(<Listenable>[scroll, controller]),
                    selfBox: () => context.findRenderObject() as RenderBox?,
                  ),
                ),
              ),
            ),
            ),
          ),
          ),
        );
      },
    );
  }
}

/// What the gutter shows for the text as it is now, and what a tap on it does.
final class _GutterModel {
  _GutterModel({
    required this.controller,
    required this.findEditable,
    required this.style,
    required this.activeColor,
    required this.foldColor,
  });

  final CodeController controller;
  final RenderEditable? Function() findEditable;
  final TextStyle style;
  final Color activeColor;
  final Color foldColor;

  static String? _startsText;
  static List<int> _starts = const <int>[0];

  /// Where each line of the shown text starts, remembered for the last text.
  List<int> get starts {
    final String text = controller.text;
    if (!identical(text, _startsText) && text != _startsText) {
      _startsText = text;
      _starts = CodeCommands.lineStarts(text);
    }
    return _starts;
  }

  /// Whether the line (by its number in the whole file) starts a block, and
  /// whether that block is folded.
  Map<int, bool> foldHandles() {
    final Code code = controller.code;
    if (identical(code, _handlesCode)) return _handles;
    _handlesCode = code;
    return _handles = <int, bool>{
      for (final FoldableBlock block in code.foldableBlocks)
        block.firstLine: false,
      for (final FoldableBlock block in code.foldedBlocks)
        block.firstLine: true,
    };
  }

  static Code? _handlesCode;
  static Map<int, bool> _handles = const <int, bool>{};

  /// Top and height of shown line [line] in the coordinates of [self].
  (double, double)? _span(
    RenderEditable editable,
    RenderBox self,
    int line,
    List<int> starts,
  ) {
    final Rect rect = editable.getLocalRectForCaret(
      TextPosition(offset: starts[line]),
    );
    final Offset top = MatrixUtils.transformPoint(
      editable.getTransformTo(self),
      rect.topLeft,
    );
    return (top.dy, rect.height);
  }

  /// The first shown line that ends below the top edge.
  int _firstVisible(RenderEditable editable, RenderBox self, List<int> starts) {
    int low = 0;
    int high = starts.length - 1;
    while (low < high) {
      final int mid = (low + high) ~/ 2;
      final (double, double)? span = _span(editable, self, mid, starts);
      if (span != null && span.$1 + span.$2 < 0) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void paint(Canvas canvas, Size size, RenderBox self) {
    final RenderEditable? editable = findEditable();
    if (editable == null || !editable.attached || !editable.hasSize) return;
    final List<int> starts = this.starts;
    final Code code = controller.code;
    final int shown = code.hiddenLineRanges.visibleLineNumbers.length;
    final int lines = math.min(starts.length, shown);
    if (lines == 0) return;
    final Map<int, bool> handles = foldHandles();
    final int caret = controller.selection.isValid
        ? _lineOf(starts, controller.selection.extentOffset)
        : -1;
    final double right = size.width - CodeGutter._gap - CodeGutter._foldWidth;
    for (
      int line = _firstVisible(editable, self, starts);
      line < lines;
      line++
    ) {
      final (double, double)? span = _span(editable, self, line, starts);
      if (span == null || span.$1 > size.height) break;
      final int original = code.hiddenLineRanges.recoverLineIndex(line);
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: '${original + 1}',
          style: line == caret ? style.copyWith(color: activeColor) : style,
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(
        canvas,
        Offset(right - painter.width, span.$1 + (span.$2 - painter.height) / 2),
      );
      painter.dispose();
      final bool? folded = handles[original];
      if (folded != null) {
        _chevron(
          canvas,
          Offset(
            right + CodeGutter._gap + CodeGutter._foldWidth / 2,
            span.$1 + span.$2 / 2,
          ),
          folded,
        );
      }
    }
  }

  void _chevron(Canvas canvas, Offset center, bool folded) {
    final Path path = folded
        ? (Path()
            ..moveTo(center.dx - 2, center.dy - 4)
            ..lineTo(center.dx + 2, center.dy)
            ..lineTo(center.dx - 2, center.dy + 4))
        : (Path()
            ..moveTo(center.dx - 4, center.dy - 2)
            ..lineTo(center.dx, center.dy + 2)
            ..lineTo(center.dx + 4, center.dy - 2));
    canvas.drawPath(
      path,
      Paint()
        ..color = foldColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  static int _lineOf(List<int> starts, int offset) {
    int low = 0;
    int high = starts.length - 1;
    while (low < high) {
      final int mid = (low + high + 1) ~/ 2;
      if (starts[mid] <= offset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  /// A tap on a fold handle folds or unfolds its block.
  void tap(Offset position, RenderBox? self) {
    final RenderEditable? editable = findEditable();
    if (editable == null || self == null || !editable.attached) return;
    final double handleLeft =
        self.size.width - CodeGutter._foldWidth - CodeGutter._gap / 2;
    if (position.dx < handleLeft) return;
    final List<int> starts = this.starts;
    final Code code = controller.code;
    final int lines = math.min(
      starts.length,
      code.hiddenLineRanges.visibleLineNumbers.length,
    );
    final Map<int, bool> handles = foldHandles();
    for (
      int line = _firstVisible(editable, self, starts);
      line < lines;
      line++
    ) {
      final (double, double)? span = _span(editable, self, line, starts);
      if (span == null || span.$1 > position.dy) break;
      if (position.dy > span.$1 + span.$2) continue;
      final int original = code.hiddenLineRanges.recoverLineIndex(line);
      final bool? folded = handles[original];
      if (folded == null) return;
      if (folded) {
        controller.unfoldAt(original);
      } else {
        controller.foldAt(original);
      }
      return;
    }
  }
}

final class _GutterPainter extends CustomPainter {
  _GutterPainter({
    required this.model,
    required Listenable repaint,
    required this.selfBox,
  }) : super(repaint: repaint);

  final _GutterModel model;
  final RenderBox? Function() selfBox;

  @override
  void paint(Canvas canvas, Size size) {
    final RenderBox? self = selfBox();
    if (self == null) return;
    model.paint(canvas, size, self);
  }

  @override
  bool shouldRepaint(covariant _GutterPainter oldDelegate) => true;
}
