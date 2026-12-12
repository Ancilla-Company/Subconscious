import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../tokens/app_a11y.dart';

/// Which edge a floating control sits against.
enum AppFloatingSide { left, right }

/// A round floating record button: the user presses and holds it to speak.
///
/// The hold starts on the first touch (no long-press delay). Releasing on the
/// button calls [onHoldEnd]; releasing after dragging well away from it, or
/// the system taking the gesture, calls [onHoldCancel]. The look (and the
/// waves drawn while held) is [AppHoldToTalkFace].
final class AppHoldToTalkButton extends StatefulWidget {
  const AppHoldToTalkButton({
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onHoldCancel,
    this.recording = false,
    this.busy = false,
    this.diameter = AppHoldToTalkFace.defaultDiameter,
    this.semanticLabel,
    super.key,
  });

  final VoidCallback onHoldStart;
  final VoidCallback onHoldEnd;
  final VoidCallback onHoldCancel;

  /// True while the microphone is capturing; drives the waves.
  final bool recording;

  /// True while the recording is being processed; shows a spinner.
  final bool busy;
  final double diameter;

  /// Screen-reader name; null uses the translated "Hold to talk".
  final String? semanticLabel;

  @override
  State<AppHoldToTalkButton> createState() => _AppHoldToTalkButtonState();
}

final class _AppHoldToTalkButtonState extends State<AppHoldToTalkButton> {
  bool _held = false;
  bool _outside = false;

  void _down(PointerDownEvent event) {
    if (_held) return;
    setState(() {
      _held = true;
      _outside = false;
    });
    widget.onHoldStart();
  }

  void _move(PointerMoveEvent event) {
    if (!_held) return;
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox) return;
    // From the global position and the current layout, so the result stays
    // right even if the button moved or its window resized mid-hold.
    final Offset local = box.globalToLocal(event.position);
    final bool outside =
        AppHoldToTalkFace.isCancelDistance(local, widget.diameter);
    if (outside != _outside) setState(() => _outside = outside);
  }

  void _up(PointerUpEvent event) {
    if (!_held) return;
    final bool cancelled = _outside;
    setState(() {
      _held = false;
      _outside = false;
    });
    if (cancelled) {
      widget.onHoldCancel();
    } else {
      widget.onHoldEnd();
    }
  }

  void _cancel(PointerCancelEvent event) {
    if (!_held) return;
    setState(() {
      _held = false;
      _outside = false;
    });
    widget.onHoldCancel();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _cancel,
    child: AppHoldToTalkFace(
      held: _held,
      cancelling: _outside,
      recording: widget.recording,
      busy: widget.busy,
      diameter: widget.diameter,
      semanticLabel: widget.semanticLabel,
      // A screen reader's double-tap sends no pointer hold, so it toggles:
      // one tap starts talking, the next sends it.
      onTap: () {
        if (widget.recording) {
          widget.onHoldEnd();
        } else {
          widget.onHoldStart();
        }
      },
    ),
  );
}

/// The look of a hold-to-talk button, without any gesture handling, for hosts
/// that track the touch themselves (a system overlay window).
///
/// While [held] or [recording], uneven translucent glowing waves expand from
/// the centre out to [waveReach] times the [diameter] and fade away before
/// they reach the edge. The waves are painted outside the widget's own box
/// (it is [diameter] square) and never take touches. [cancelling] shows the
/// "release to cancel" state.
final class AppHoldToTalkFace extends StatefulWidget {
  const AppHoldToTalkFace({
    this.held = false,
    this.cancelling = false,
    this.recording = false,
    this.busy = false,
    this.diameter = defaultDiameter,
    this.semanticLabel,
    this.onTap,
    this.onLongPress,
    super.key,
  });

  static const double defaultDiameter = 64;

  /// How far the waves reach, as a multiple of the button's diameter (the
  /// waves' own diameter, so 3.5 is 1.75 diameters out from the centre).
  static const double waveReach = 3.5;

  /// Room around the button for its shadow and the pressed scale.
  static const double idleMargin = 14;

  /// True when a finger at [local] (relative to the button's top-left) is far
  /// enough away that releasing there cancels the recording.
  static bool isCancelDistance(Offset local, double diameter) =>
      (local - Offset(diameter / 2, diameter / 2)).distance > diameter;

  final bool held;
  final bool cancelling;
  final bool recording;
  final bool busy;
  final double diameter;

  /// Screen-reader name; null uses the translated "Hold to talk".
  final String? semanticLabel;

  /// Assistive-technology actions (double-tap, double-tap and hold). The look
  /// has no gesture handling of its own; hosts that track touches themselves
  /// pass these so a screen reader can still operate the control.
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<AppHoldToTalkFace> createState() => _AppHoldToTalkFaceState();
}

final class _AppHoldToTalkFaceState extends State<AppHoldToTalkFace>
    with TickerProviderStateMixin {
  // Runs the wave phase; only ticks while there is something to draw.
  late final AnimationController _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3200),
  );

  // Fades the waves in and out so a release never snaps them off.
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );

  @override
  void initState() {
    super.initState();
    _fade.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.dismissed) _phase.stop();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncWaves();
  }

  @override
  void didUpdateWidget(AppHoldToTalkFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncWaves();
  }

  void _syncWaves() {
    // Reduced motion: no waves at all, only the pressed/recording state.
    if (!AppA11y.reduceMotion(context) &&
        (widget.recording || widget.held) &&
        !widget.cancelling) {
      if (!_phase.isAnimating) _phase.repeat();
      _fade.forward();
    } else {
      _fade.reverse();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final double d = widget.diameter;
    final double span = d * AppHoldToTalkFace.waveReach;
    final bool cancelling = widget.held && widget.cancelling;
    final bool pressed = widget.held && !widget.cancelling;
    final bool reduceMotion = AppA11y.reduceMotion(context);
    return Semantics(
      button: true,
      label: widget.semanticLabel ?? context.tr('kit.holdToTalk', 'Hold to talk'),
      toggled: widget.recording,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: SizedBox(
        width: d,
        height: d,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: <Widget>[
            Positioned(
              left: -(span - d) / 2,
              top: -(span - d) / 2,
              width: span,
              height: span,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: Listenable.merge(<Listenable>[_phase, _fade]),
                      builder: (BuildContext context, Widget? child) =>
                          CustomPaint(
                            painter: AppWavePainter(
                              progress: _phase.value,
                              opacity: Curves.easeOut.transform(_fade.value),
                              color: colors.primary,
                              buttonRadius: d / 2,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
            AnimatedScale(
              scale: pressed ? 1.08 : 1,
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 120),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cancelling ? colors.errorContainer : colors.primary,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: colors.shadow.withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: SizedBox.square(
                  dimension: d,
                  child: Center(
                    child: widget.busy
                        ? (reduceMotion
                              ? Icon(
                                  Icons.hourglass_top,
                                  size: d * 0.38,
                                  color: colors.onPrimary,
                                )
                              : SizedBox.square(
                                  dimension: d * 0.38,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: colors.onPrimary,
                                  ),
                                ))
                        : Icon(
                            cancelling ? Icons.close_rounded : Icons.mic_rounded,
                            size: d * 0.46,
                            color: cancelling
                                ? colors.onErrorContainer
                                : colors.onPrimary,
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the expanding, uneven, glowing wave rings of [AppHoldToTalkFace].
/// Public so it can be tested.
///
/// [progress] is the 0..1 phase of the looping animation and [opacity] scales
/// everything (0 draws nothing). The canvas is square and the waves are
/// centred in it; each wave grows from [buttonRadius] to just inside the
/// canvas edge while fading to nothing, so none is ever cut off.
final class AppWavePainter extends CustomPainter {
  const AppWavePainter({
    required this.progress,
    required this.opacity,
    required this.color,
    required this.buttonRadius,
    this.waveCount = 4,
  });

  final double progress;
  final double opacity;
  final Color color;
  final double buttonRadius;
  final int waveCount;

  static const int _points = 72;

  /// Radius multiplier for one wave at [angle]: gives each ring a lumpy,
  /// slowly changing outline instead of a perfect circle.
  static double unevenness(double angle, double phase, int wave) {
    final double turn = 2 * math.pi * phase;
    return 1 +
        0.07 * math.sin(3 * angle + wave * 1.9 + turn) +
        0.05 * math.sin(5 * angle - wave * 2.7 - 2 * turn) +
        0.03 * math.sin(2 * angle + wave * 0.8 + 3 * turn);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0) return;
    final Offset center = size.center(Offset.zero);
    final double maxRadius = size.shortestSide / 2;
    for (int wave = 0; wave < waveCount; wave++) {
      final double t = (progress + wave / waveCount) % 1;
      // Ease out: quick away from the button, slow as it fades.
      final double grown = Curves.easeOutCubic.transform(t);
      final double radius =
          buttonRadius + (maxRadius * 0.9 - buttonRadius) * grown;
      final double fade = math.pow(1 - t, 1.6).toDouble();
      // Soft in at the start so a wave does not pop out of the button.
      final double appear = Curves.easeIn.transform((t * 6).clamp(0, 1));
      final double alpha = (0.55 * fade * appear * opacity).clamp(0, 1);
      if (alpha <= 0.004) continue;

      final Path path = Path();
      for (int i = 0; i <= _points; i++) {
        final double angle = 2 * math.pi * i / _points;
        final double r = radius * unevenness(angle, progress, wave);
        final Offset p = center + Offset(math.cos(angle), math.sin(angle)) * r;
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      path.close();

      final double width = buttonRadius * (0.55 * (1 - t) + 0.12);
      // A wide blurred ring for the glow, then a thinner brighter core.
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 1.8
          ..color = color.withValues(alpha: alpha * 0.55)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, width * 0.9),
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 0.5
          ..color = color.withValues(alpha: alpha * 0.8)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, width * 0.25),
      );
    }
  }

  @override
  bool shouldRepaint(AppWavePainter old) =>
      old.progress != progress ||
      old.opacity != opacity ||
      old.color != color ||
      old.buttonRadius != buttonRadius ||
      old.waveCount != waveCount;
}
