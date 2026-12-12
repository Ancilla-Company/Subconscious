import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../l10n/app_strings.dart';

/// The 5px draggable handle between two resizable desktop panels, with a 1px
/// `outlineVariant` rule in the middle. Reports horizontal drags through
/// [onDragUpdate] and arrow keys through [onKeyboardResize]; with neither
/// callback it is a plain, non-interactive rule.
///
/// Keyboard and screen-reader users get a focusable separator: Left/Right
/// move the divider by [keyboardStep] (Shift: [keyboardLargeStep]) and
/// assistive "increase"/"decrease" actions move it by [keyboardStep].
final class AppPanelDivider extends StatefulWidget {
  const AppPanelDivider({
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.onKeyboardResize,
    this.semanticLabel,
    this.semanticValue,
    this.semanticIncreasedValue,
    this.semanticDecreasedValue,
    super.key,
  });

  /// Width of the handle in logical pixels.
  static const double width = 5;

  /// Pixels moved by one arrow key press.
  static const double keyboardStep = 16;

  /// Pixels moved by one Shift+arrow key press.
  static const double keyboardLargeStep = 64;

  final GestureDragStartCallback? onDragStart;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;

  /// Called with the signed distance (logical pixels) to move the divider:
  /// negative is left, positive is right.
  final ValueChanged<double>? onKeyboardResize;

  /// Screen-reader name, current value and the values after an increase or
  /// decrease (for example "320 pixels").
  final String? semanticLabel;
  final String? semanticValue;
  final String? semanticIncreasedValue;
  final String? semanticDecreasedValue;

  @override
  State<AppPanelDivider> createState() => _AppPanelDividerState();
}

final class _AppPanelDividerState extends State<AppPanelDivider> {
  bool _focused = false;

  /// The pointer is over the handle. It then shows a highlighted handle
  /// whatever the theme's borders setting, so a divider stays discoverable
  /// when borders (and so the 1px rule) are hidden.
  bool _hovered = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final ValueChanged<double>? resize = widget.onKeyboardResize;
    if (resize == null || event is KeyUpEvent) return KeyEventResult.ignored;
    final double step = HardwareKeyboard.instance.isShiftPressed
        ? AppPanelDivider.keyboardLargeStep
        : AppPanelDivider.keyboardStep;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      resize(-step);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      resize(step);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool keyboard = widget.onKeyboardResize != null;
    final Widget handle = ColoredBox(
      color: colors.surface,
      child: SizedBox(
        width: AppPanelDivider.width,
        height: double.infinity,
        child: Stack(
          children: <Widget>[
            Positioned(
              left: _focused || _hovered ? 1 : 2,
              top: 0,
              bottom: 0,
              width: _focused || _hovered ? 3 : 1,
              child: ColoredBox(
                key: const ValueKey<String>('app-panel-divider-rule'),
                color: _focused
                    ? colors.primary
                    : _hovered
                    ? colors.primary.withValues(alpha: 0.5)
                    : colors.outlineVariant,
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.onDragUpdate == null && !keyboard) return handle;
    Widget result = MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (PointerEnterEvent _) => setState(() => _hovered = true),
      onExit: (PointerExitEvent _) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: widget.onDragStart,
        onHorizontalDragUpdate: widget.onDragUpdate,
        onHorizontalDragEnd: widget.onDragEnd,
        onHorizontalDragCancel: () =>
            widget.onDragEnd?.call(DragEndDetails()),
        child: handle,
      ),
    );
    if (keyboard) {
      result = Focus(
        onKeyEvent: _onKey,
        onFocusChange: (bool value) => setState(() => _focused = value),
        child: result,
      );
    }
    return Semantics(
      container: true,
      label:
          widget.semanticLabel ??
          context.tr('kit.panel.resize', 'Resize panels'),
      value: widget.semanticValue,
      // Flutter requires a value, an increased value and a decreased value
      // together (or none), so they are only set when there is a value.
      increasedValue: widget.semanticValue == null
          ? null
          : widget.semanticIncreasedValue ?? widget.semanticValue,
      decreasedValue: widget.semanticValue == null
          ? null
          : widget.semanticDecreasedValue ?? widget.semanticValue,
      focusable: keyboard,
      focused: keyboard ? _focused : null,
      onIncrease: keyboard
          ? () => widget.onKeyboardResize!(AppPanelDivider.keyboardStep)
          : null,
      onDecrease: keyboard
          ? () => widget.onKeyboardResize!(-AppPanelDivider.keyboardStep)
          : null,
      child: result,
    );
  }
}
/// A full-height 1px vertical rule (between a sidebar and the panels).
final class AppVerticalRule extends StatelessWidget {
  const AppVerticalRule({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 1,
    height: double.infinity,
    child: ColoredBox(color: Theme.of(context).colorScheme.outlineVariant),
  );
}

/// A short horizontal rule that separates groups of buttons in a sidebar.
final class AppSidebarDivider extends StatelessWidget {
  const AppSidebarDivider({super.key});

  @override
  Widget build(BuildContext context) => Divider(
    height: 1,
    thickness: 1,
    indent: 4,
    endIndent: 4,
    color: Theme.of(context).colorScheme.outlineVariant,
  );
}
