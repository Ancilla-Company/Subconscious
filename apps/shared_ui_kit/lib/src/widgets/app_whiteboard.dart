import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// An infinite, pannable and zoomable canvas with a dot-grid background, in
/// the spirit of React Flow's viewport. This first version only does the
/// viewport: drag the empty canvas to pan, scroll (or pinch) to zoom, and the
/// dot grid follows along so the surface reads as one endless sheet.
///
/// Children are laid out in *canvas* coordinates through [AppWhiteboardNode]:
/// their `offset` is a point on the infinite sheet, not a screen position, so
/// they pan and scale with the viewport. Place any widget inside a node; the
/// board does not care what it is.
///
/// A controller is optional. Pass one to read or drive the viewport (recentre,
/// zoom to a level, reset); leave it null and the board keeps its own.
///
/// ```dart
/// AppWhiteboard(
///   children: <AppWhiteboardNode>[
///     AppWhiteboardNode(offset: Offset.zero, child: MyCard()),
///     AppWhiteboardNode(offset: const Offset(240, 80), child: MyCard()),
///   ],
/// )
/// ```
final class AppWhiteboard extends StatefulWidget {
  const AppWhiteboard({
    this.children = const <AppWhiteboardNode>[],
    this.edges = const <AppWhiteboardEdge>[],
    this.fit,
    this.fitPadding = 32,
    this.maxFitScale = 1,
    this.controller,
    this.minScale = 0.2,
    this.maxScale = 4,
    this.dotSpacing = 24,
    this.dotRadius = 1,
    this.background,
    this.dotColor,
    super.key,
  }) : assert(minScale > 0, 'minScale must be positive'),
       assert(maxScale >= minScale, 'maxScale must be >= minScale'),
       assert(dotSpacing > 0, 'dotSpacing must be positive');

  /// The nodes placed on the canvas, each at its own canvas-space offset.
  final List<AppWhiteboardNode> children;

  /// Arrows drawn between canvas points, under the nodes. They follow pan and
  /// zoom with the nodes; point them at node edges you computed yourself.
  final List<AppWhiteboardEdge> edges;

  /// A canvas-space rectangle to frame. Whenever it changes (and once the
  /// board has a size) the viewport zooms and pans to show it, centred, with
  /// [fitPadding] around it and never zoomed in past [maxFitScale]. Leave it
  /// null for a board that starts at the origin. The user can still pan and
  /// zoom afterwards; it only reframes when this rectangle changes.
  final Rect? fit;

  /// Screen pixels kept clear around the [fit] rectangle.
  final double fitPadding;

  /// The most [fit] will zoom in, so a tiny diagram is not blown up.
  final double maxFitScale;

  /// Drives and reads the viewport. The board makes its own when null.
  final AppWhiteboardController? controller;

  /// The tightest and widest zoom the viewport allows.
  final double minScale;
  final double maxScale;

  /// The gap between dots in canvas pixels (before zoom).
  final double dotSpacing;

  /// The radius of each dot in canvas pixels (before zoom).
  final double dotRadius;

  /// The canvas fill. Defaults to the theme's `surface`.
  final Color? background;

  /// The dot colour. Defaults to a faint `onSurface`.
  final Color? dotColor;

  @override
  State<AppWhiteboard> createState() => _AppWhiteboardState();
}

class _AppWhiteboardState extends State<AppWhiteboard> {
  AppWhiteboardController? _own;
  AppWhiteboardController get _controller =>
      widget.controller ?? (_own ??= AppWhiteboardController());

  Offset? _panLast;
  Rect? _fitted;

  @override
  void didUpdateWidget(AppWhiteboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The clamps may have changed; keep the live viewport inside them.
    _controller._applyLimits(widget.minScale, widget.maxScale);
  }

  // Frames [AppWhiteboard.fit] once the board's size is known, and again only
  // when that rectangle changes, so the user's own panning is not undone.
  void _fitIfNeeded(Size size) {
    final Rect? target = widget.fit;
    if (target == null || target == _fitted || size.isEmpty) return;
    _fitted = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controller.fitRect(
        target,
        size,
        padding: widget.fitPadding,
        min: widget.minScale,
        max: math.min(widget.maxScale, widget.maxFitScale),
      );
    });
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  // Scroll wheel / trackpad: zoom toward the pointer so the point under the
  // cursor stays put, the way React Flow and map viewers behave.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final double factor = event.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1;
    _controller._zoomAround(
      event.localPosition,
      factor,
      widget.minScale,
      widget.maxScale,
    );
  }

  void _onScaleStart(ScaleStartDetails details) {
    _panLast = details.localFocalPoint;
    _controller._gestureStartScale = _controller.scale;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    // Pan from the focal point delta; pinch from the scale factor. Both are
    // anchored at the focal point so the content under the fingers holds.
    final Offset focal = details.localFocalPoint;
    final Offset panDelta = _panLast == null ? Offset.zero : focal - _panLast!;
    _panLast = focal;
    _controller._panBy(panDelta);
    if (details.scale != 1) {
      final double target = _controller._gestureStartScale * details.scale;
      _controller._zoomTo(focal, target, widget.minScale, widget.maxScale);
    }
  }

  void _onScaleEnd(ScaleEndDetails details) => _panLast = null;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Color background = widget.background ?? colors.surface;
    final Color dots =
        widget.dotColor ?? colors.onSurface.withValues(alpha: 0.18);

    return ClipRect(
      child: ColoredBox(
        color: background,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            _fitIfNeeded(constraints.biggest);
            return _board(context, dots);
          },
        ),
      ),
    );
  }

  Widget _board(BuildContext context, Color dots) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Listener(
      onPointerSignal: _onPointerSignal,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: _onScaleStart,
        onScaleUpdate: _onScaleUpdate,
        onScaleEnd: _onScaleEnd,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, _) {
            final double scale = _controller.scale;
            final Offset offset = _controller.offset;
            return CustomPaint(
              painter: _DotGridPainter(
                offset: offset,
                scale: scale,
                spacing: widget.dotSpacing,
                radius: widget.dotRadius,
                color: dots,
              ),
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    // Arrows sit under the nodes and share their transform.
                    if (widget.edges.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _EdgePainter(
                              edges: widget.edges,
                              offset: offset,
                              scale: scale,
                              fallbackColor: colors.onSurfaceVariant,
                              labelBackground: colors.surface,
                              labelStyle: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        ),
                      ),
                    // A node sits at canvas (nx, ny); on screen that is
                    // offset + canvas * scale, and the node itself scales.
                    for (final AppWhiteboardNode node in widget.children)
                      Positioned(
                        left: offset.dx + node.offset.dx * scale,
                        top: offset.dy + node.offset.dy * scale,
                        child: Transform.scale(
                          scale: scale,
                          alignment: Alignment.topLeft,
                          child: node.child,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// An arrow from one canvas point to another, drawn under the nodes of an
/// [AppWhiteboard]. Points are in canvas coordinates; aim them at the edges of
/// the nodes you placed.
///
/// A [loop] edge (one that goes back to an earlier node) bows out sideways
/// instead of crossing the diagram, so a cycle stays readable. An optional
/// [label] is drawn at the middle of the line.
final class AppWhiteboardEdge {
  const AppWhiteboardEdge({
    required this.from,
    required this.to,
    this.label,
    this.color,
    this.loop = false,
    this.dashed = false,
  });

  final Offset from;
  final Offset to;
  final String? label;

  /// Defaults to a muted theme colour.
  final Color? color;

  /// Bow the line out to one side, for an edge that goes back.
  final bool loop;

  /// Draw a dashed line, for an edge that is a fallback or default.
  final bool dashed;

  /// The point halfway along the drawn curve (where the label sits).
  Offset get midpoint => _AppWhiteboardCurve.of(this).at(0.5);
}

/// The quadratic curve an [AppWhiteboardEdge] follows. Public to the library
/// only so the painter and [AppWhiteboardEdge.midpoint] agree.
final class _AppWhiteboardCurve {
  _AppWhiteboardCurve(this.from, this.control, this.to);

  factory _AppWhiteboardCurve.of(AppWhiteboardEdge edge) {
    final Offset middle = Offset.lerp(edge.from, edge.to, 0.5)!;
    if (!edge.loop) return _AppWhiteboardCurve(edge.from, middle, edge.to);
    // Bow perpendicular to the line; for a vertical line that is sideways.
    final Offset direction = edge.to - edge.from;
    final double length = direction.distance == 0 ? 1 : direction.distance;
    final Offset normal = Offset(-direction.dy / length, direction.dx / length);
    final double bow = math.max(60, length * 0.35);
    return _AppWhiteboardCurve(edge.from, middle + normal * bow, edge.to);
  }

  final Offset from;
  final Offset control;
  final Offset to;

  Offset at(double t) {
    final double u = 1 - t;
    return from * (u * u) + control * (2 * u * t) + to * (t * t);
  }

  /// The direction of travel at the end, for the arrowhead.
  Offset get endDirection {
    final Offset d = to - control;
    return d.distance == 0 ? to - from : d;
  }
}

class _EdgePainter extends CustomPainter {
  _EdgePainter({
    required this.edges,
    required this.offset,
    required this.scale,
    required this.fallbackColor,
    required this.labelBackground,
    required this.labelStyle,
  });

  final List<AppWhiteboardEdge> edges;
  final Offset offset;
  final double scale;
  final Color fallbackColor;
  final Color labelBackground;
  final TextStyle? labelStyle;

  Offset _screen(Offset canvas) => offset + canvas * scale;

  @override
  void paint(Canvas canvas, Size size) {
    for (final AppWhiteboardEdge edge in edges) {
      final Color color = edge.color ?? fallbackColor;
      final _AppWhiteboardCurve curve = _AppWhiteboardCurve.of(edge);
      final Offset start = _screen(curve.from);
      final Offset control = _screen(curve.control);
      final Offset end = _screen(curve.to);
      final Paint stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, 1.5 * scale)
        ..strokeCap = StrokeCap.round;

      final Path path = Path()
        ..moveTo(start.dx, start.dy)
        ..quadraticBezierTo(control.dx, control.dy, end.dx, end.dy);
      if (edge.dashed) {
        _drawDashed(canvas, path, stroke, 6 * scale, 4 * scale);
      } else {
        canvas.drawPath(path, stroke);
      }

      // Arrowhead at the end, pointing along the curve's last segment.
      final Offset heading = end - control;
      final double length = heading.distance;
      if (length > 0) {
        final Offset unit = heading / length;
        final Offset side = Offset(-unit.dy, unit.dx);
        final double size = 9 * scale;
        final Path head = Path()
          ..moveTo(end.dx, end.dy)
          ..lineTo((end - unit * size + side * size * 0.5).dx,
              (end - unit * size + side * size * 0.5).dy)
          ..lineTo((end - unit * size - side * size * 0.5).dx,
              (end - unit * size - side * size * 0.5).dy)
          ..close();
        canvas.drawPath(head, Paint()..color = color);
      }

      final String? label = edge.label;
      if (label != null && label.isNotEmpty && scale >= 0.45) {
        final Offset at = _screen(curve.at(0.5));
        final TextPainter text = TextPainter(
          text: TextSpan(
            text: label,
            style: (labelStyle ?? const TextStyle(fontSize: 11)).copyWith(
              color: color,
              fontSize: (labelStyle?.fontSize ?? 11) * scale,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: 160 * scale);
        final Rect box = Rect.fromCenter(
          center: at,
          width: text.width + 8 * scale,
          height: text.height + 4 * scale,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(box, Radius.circular(4 * scale)),
          Paint()..color = labelBackground,
        );
        text.paint(canvas, box.topLeft + Offset(4 * scale, 2 * scale));
      }
    }
  }

  void _drawDashed(
    Canvas canvas,
    Path path,
    Paint paint,
    double dash,
    double gap,
  ) {
    for (final metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double next = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.edges != edges ||
      old.offset != offset ||
      old.scale != scale ||
      old.fallbackColor != fallbackColor ||
      old.labelBackground != labelBackground ||
      old.labelStyle != labelStyle;
}

/// One widget placed on the canvas at a point in canvas space.
final class AppWhiteboardNode {
  const AppWhiteboardNode({required this.offset, required this.child});

  /// The node's top-left corner in canvas coordinates (before pan and zoom).
  final Offset offset;

  /// The widget drawn at [offset].
  final Widget child;
}

/// Drives an [AppWhiteboard]'s viewport: the translation [offset] (screen
/// pixels) and [scale] (zoom). Listenable, so the board repaints on change.
///
/// The screen position of a canvas point `p` is `offset + p * scale`.
final class AppWhiteboardController extends ChangeNotifier {
  AppWhiteboardController({Offset offset = Offset.zero, double scale = 1})
    : _offset = offset,
      _scale = scale;

  Offset _offset;
  double _scale;
  double _gestureStartScale = 1;

  /// The screen-pixel translation applied to the whole canvas.
  Offset get offset => _offset;

  /// The current zoom, where 1 is one canvas pixel to one screen pixel.
  double get scale => _scale;

  /// Converts a screen point to its canvas-space coordinate.
  Offset toCanvas(Offset screen) => (screen - _offset) / _scale;

  /// Converts a canvas point to its on-screen position.
  Offset toScreen(Offset canvas) => _offset + canvas * _scale;

  /// Zooms and pans so the canvas rectangle [rect] fills a viewport of
  /// [viewport] size, centred, with [padding] screen pixels around it. The zoom
  /// stays within [min]..[max], so a small diagram is centred rather than
  /// blown up, and a large one is shrunk to fit.
  void fitRect(
    Rect rect,
    Size viewport, {
    double padding = 32,
    double min = 0.2,
    double max = 1,
  }) {
    if (rect.isEmpty || viewport.isEmpty) return;
    final double width = math.max(1, viewport.width - padding * 2);
    final double height = math.max(1, viewport.height - padding * 2);
    final double fitted = math.min(width / rect.width, height / rect.height);
    _scale = fitted.clamp(min, max);
    _offset = Offset(viewport.width, viewport.height) / 2 - rect.center * _scale;
    notifyListeners();
  }

  /// Resets the viewport to the origin at 1:1.
  void reset() {
    _offset = Offset.zero;
    _scale = 1;
    notifyListeners();
  }

  /// Zooms by [factor] (1.1 steps in, 0.9 steps out) around a fixed screen
  /// point [pivot], clamped to [min]..[max]. Use this to drive zoom from a
  /// button or shortcut; the scroll wheel and pinch are wired in the board.
  void zoomBy(
    double factor, {
    required Offset pivot,
    double min = 0.2,
    double max = 4,
  }) => _zoomTo(pivot, _scale * factor, min, max);

  /// Puts canvas point [canvas] at screen point [screen] without changing the
  /// zoom. With both left at their defaults this centres the origin at the
  /// top-left; pass a viewport-centre [screen] to centre it in the middle.
  void centerOn({Offset canvas = Offset.zero, Offset screen = Offset.zero}) {
    _offset = screen - canvas * _scale;
    notifyListeners();
  }

  void _panBy(Offset delta) {
    if (delta == Offset.zero) return;
    _offset += delta;
    notifyListeners();
  }

  // Zoom by [factor] keeping [pivot] (screen space) fixed on the canvas.
  void _zoomAround(Offset pivot, double factor, double min, double max) =>
      _zoomTo(pivot, _scale * factor, min, max);

  void _zoomTo(Offset pivot, double target, double min, double max) {
    final double next = target.clamp(min, max);
    if (next == _scale) return;
    // Keep the canvas point under the pivot anchored: solve offset so that
    // pivot maps to the same canvas coordinate before and after the change.
    final Offset canvasAtPivot = (pivot - _offset) / _scale;
    _scale = next;
    _offset = pivot - canvasAtPivot * _scale;
    notifyListeners();
  }

  void _applyLimits(double min, double max) {
    final double clamped = _scale.clamp(min, max);
    if (clamped != _scale) {
      _scale = clamped;
      notifyListeners();
    }
  }
}

/// Paints the dot grid in screen space so it tiles infinitely: the dot spacing
/// scales with the zoom, and the pattern is offset by the viewport translation
/// modulo the spacing, so panning slides the dots rather than redrawing a
/// bounded field.
class _DotGridPainter extends CustomPainter {
  _DotGridPainter({
    required this.offset,
    required this.scale,
    required this.spacing,
    required this.radius,
    required this.color,
  });

  final Offset offset;
  final double scale;
  final double spacing;
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double step = spacing * scale;
    // Below a few pixels the dots merge into noise; drop them instead.
    if (step < 4) return;

    final double dotRadius = (radius * scale).clamp(0.5, 3);
    final Paint paint = Paint()..color = color;

    // The first dot visible on each axis: the viewport translation carried
    // back into the [0, step) range so the field aligns to canvas origin.
    double startX = offset.dx % step;
    if (startX > 0) startX -= step;
    double startY = offset.dy % step;
    if (startY > 0) startY -= step;

    for (double x = startX; x <= size.width; x += step) {
      for (double y = startY; y <= size.height; y += step) {
        canvas.drawCircle(Offset(x, y), dotRadius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) =>
      old.offset != offset ||
      old.scale != scale ||
      old.spacing != spacing ||
      old.radius != radius ||
      old.color != color;
}
