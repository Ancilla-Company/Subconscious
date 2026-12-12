import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../tokens/app_colors.dart';

/// Connection state shown by an [AppStatusDot].
enum AppStatus {
  connected(AppColors.statusConnected, 'connected'),
  connecting(AppColors.statusConnecting, 'connecting'),
  disconnected(AppColors.statusDisconnected, 'disconnected');

  const AppStatus(this.color, this.defaultLabel);

  /// The token colour for this state.
  final Color color;
  final String defaultLabel;
}

/// A small coloured dot for a connection state, with an optional text label.
/// The colours are the `AppColors.status*` tokens.
final class AppStatusDot extends StatelessWidget {
  const AppStatusDot({
    required this.status,
    this.label,
    this.showLabel = true,
    this.size = 8,
    this.subject,
    super.key,
  });

  final AppStatus status;

  /// Text next to the dot; defaults to the state name.
  final String? label;

  /// Hide to show only the dot (the label still names it for screen readers).
  final bool showLabel;
  final double size;

  /// What the status is about (for example Engine). Screen readers hear
  /// Engine: Connected, and a change is announced as a live region.
  final String? subject;

  /// The row centres the dot on the label's line box, but lowercase glyphs sit
  /// below that centre (the line reserves room above for ascenders), so the
  /// text looked low next to the dot. Lift it by about a tenth of the font
  /// size, which centres the x-height on the dot. Paint-only: layout and hit
  /// testing are unchanged.
  Widget _label(BuildContext context, String text) {
    final TextStyle? style = Theme.of(context).textTheme.labelMedium;
    final double lift = (style?.fontSize ?? 12) * 0.2;
    return Transform.translate(
      offset: Offset(0, -lift),
      child: Text(text, style: style),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String text =
        label ??
        switch (status) {
          AppStatus.connected => context.tr('kit.status.connected', 'connected'),
          AppStatus.connecting => context.tr(
            'kit.status.connecting',
            'connecting',
          ),
          AppStatus.disconnected => context.tr(
            'kit.status.disconnected',
            'disconnected',
          ),
        };
    final String spoken = subject == null
        ? text
        : context.tr(
            'kit.status.spoken',
            '{subject}: {text}',
            args: <String, Object?>{'subject': subject, 'text': text},
          );
    final Widget dot = Semantics(
      label: spoken,
      liveRegion: true,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(
              color: status.color,
              shape: BoxShape.circle,
            ),
            child: SizedBox.square(dimension: size),
          ),
          if (showLabel) ...<Widget>[
            const SizedBox(width: 6),
            _label(context, text),
          ],
        ],
      ),
    );
    // The dot alone says nothing visually; a tooltip names it on hover/long press.
    return showLabel ? dot : Tooltip(message: spoken, child: dot);
  }
}
