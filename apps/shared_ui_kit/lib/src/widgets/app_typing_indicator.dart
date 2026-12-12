import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../tokens/app_a11y.dart';

/// Three pulsing dots shown in an assistant bubble while a reply has not
/// started to arrive.
final class AppTypingIndicator extends StatefulWidget {
  const AppTypingIndicator({this.dotSize = 6, this.color, super.key});

  final double dotSize;

  /// Null uses `onSurfaceVariant`.
  final Color? color;

  @override
  State<AppTypingIndicator> createState() => _AppTypingIndicatorState();
}

final class _AppTypingIndicatorState extends State<AppTypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion: static dots instead of pulsing ones.
    if (AppA11y.reduceMotion(context)) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color color =
        widget.color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Semantics(
      label: context.tr('kit.assistantTyping', 'Assistant is typing'),
      child: ExcludeSemantics(
        child: SizedBox(
          height: 20,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (BuildContext context, Widget? _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (int i = 0; i < 3; i++) ...<Widget>[
                  if (i > 0) const SizedBox(width: 4),
                  Opacity(
                    opacity: AppA11y.reduceMotion(context)
                        ? 0.6
                        : 0.25 +
                        0.75 *
                            math.max(
                              0,
                              math.sin(
                                (_controller.value - i * 0.15) * 2 * math.pi,
                              ),
                            ),
                    child: Container(
                      width: widget.dotSize,
                      height: widget.dotSize,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
