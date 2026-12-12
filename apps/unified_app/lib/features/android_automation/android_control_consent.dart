import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'android_automation_controller.dart';
import 'android_tool_definitions.dart';

/// Shows the on-device consent dialog for `request_control` over the app's
/// root navigator and returns whether the user allowed it. No answer within
/// [timeout] counts as "no".
///
/// Built from the shared UI kit ([showAppDialog], [AppDialog]).
Future<bool> showAndroidControlConsent(
  GlobalKey<NavigatorState> navigatorKey,
  ControlRequest request, {
  Duration timeout = const Duration(
    seconds: AndroidToolDefinitions.consentTimeoutSeconds,
  ),
}) async {
  final BuildContext? context = navigatorKey.currentContext;
  if (context == null) return false;
  final bool? allowed = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (BuildContext context) =>
        AndroidControlConsentDialog(request: request, timeout: timeout),
  );
  return allowed ?? false;
}

/// "Allow device control?": the reason, the time limit and the action budget,
/// and what the agent can do. Pops true on Allow, false on "Don't allow" or
/// when [timeout] passes.
final class AndroidControlConsentDialog extends StatefulWidget {
  const AndroidControlConsentDialog({
    required this.request,
    required this.timeout,
    super.key,
  });

  final ControlRequest request;
  final Duration timeout;

  @override
  State<AndroidControlConsentDialog> createState() =>
      _AndroidControlConsentDialogState();
}

final class _AndroidControlConsentDialogState
    extends State<AndroidControlConsentDialog> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.timeout, () {
      if (mounted) Navigator.of(context).pop(false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ControlRequest request = widget.request;
    final TextStyle? note = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return AppDialog(
      title: context.tr('android.consent.title', 'Allow device control?'),
      width: 360,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            context.tr(
              'android.consent.intro',
              'The Subconscious AI agent wants to use this phone for you.',
            ),
          ),
          AppFieldLabel(context.tr('android.consent.why', 'Why')),
          Text(request.reason),
          AppFieldLabel(context.tr('android.consent.limits', 'Limits')),
          Text(
            context.tr(
              'android.consent.limitsText',
              '{time}, up to {actions} actions.',
              args: <String, Object?>{
                'time': _minutes(context, request.minutes),
                'actions': request.maxActions,
              },
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr(
              'android.consent.capabilities',
              'While allowed, it can read the screen, take screenshots, and '
                  'tap, swipe, type and press system keys. Passwords and content '
                  'apps mark as sensitive are hidden from it. A small bar shows '
                  'while it works; use it to pause or stop at any time.',
            ),
            style: note,
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('android.consent.deny', "Don't allow")),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.tr('android.consent.allow', 'Allow')),
        ),
      ],
    );
  }

  static String _minutes(BuildContext context, int minutes) => minutes == 1
      ? context.tr('android.consent.oneMinute', '1 minute')
      : context.tr(
          'android.consent.minutes',
          '{n} minutes',
          args: <String, Object?>{'n': minutes},
        );
}
