import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// Speaks [message] to a screen reader. A no-op when none is running.
void announceToScreenReader(BuildContext context, String message) {
  if (message.isEmpty || !context.mounted) return;
  // ignore: discarded_futures
  SemanticsService.sendAnnouncement(
    View.of(context),
    message,
    Directionality.of(context),
  );
}
