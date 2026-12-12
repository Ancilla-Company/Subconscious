import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'android_automation_controller.dart';

/// The settings entry for AI device control (Android only): what it is, whether
/// the accessibility service is on, a button that opens the system settings
/// where it is turned on, and the running session with a Stop button.
///
/// Built from the shared UI kit; the caller wraps the page in [AppFormTheme].
final class AndroidAutomationSettings extends StatelessWidget {
  const AndroidAutomationSettings({required this.controller, super.key});

  final AndroidAutomationController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (BuildContext context, Widget? child) {
      final TextStyle? note = Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
      final bool connected = controller.connected;
      final bool waiting = controller.enabled && !connected;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppSectionHeading(
            title: context.tr('android.settings.title', 'AI device control'),
            topSpace: 0,
          ),
          Text(
            context.tr(
              'android.settings.description',
              'Lets the Subconscious AI agent read the screen and tap, swipe and '
                  'type for you in other apps. It is an AI agent, not an assistive '
                  'tool, so it only acts while you allow a control session: it asks '
                  'first, with a time limit and an action budget, and a small bar '
                  'on screen lets you pause or stop it. Passwords and content apps '
                  'mark as sensitive are hidden from it.',
            ),
            style: note,
          ),
          const SizedBox(height: 12),
          Padding(
            key: const ValueKey<String>('android-automation-status'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: AppStatusDot(
              status: connected
                  ? AppStatus.connected
                  : waiting
                  ? AppStatus.connecting
                  : AppStatus.disconnected,
              label: connected
                  ? context.tr(
                      'android.settings.serviceOn',
                      'Accessibility service is on',
                    )
                  : waiting
                  ? context.tr(
                      'android.settings.serviceStarting',
                      'Accessibility service is starting',
                    )
                  : context.tr(
                      'android.settings.serviceOff',
                      'Accessibility service is off',
                    ),
            ),
          ),
          if (controller.session.isLive)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                controller.session.state == 'paused'
                    ? context.tr(
                        'android.settings.sessionPaused',
                        'Paused session: {reason} ({used} of {max} actions used).',
                        args: <String, Object?>{
                          'reason': controller.session.reason,
                          'used': controller.session.actionsUsed,
                          'max': controller.session.actionsMax,
                        },
                      )
                    : context.tr(
                        'android.settings.sessionActive',
                        'Active session: {reason} ({used} of {max} actions used).',
                        args: <String, Object?>{
                          'reason': controller.session.reason,
                          'used': controller.session.actionsUsed,
                          'max': controller.session.actionsMax,
                        },
                      ),
              ),
            ),
          if (!connected)
            Text(
              waiting
                  ? context.tr(
                      'android.settings.serviceWaitingHelp',
                      'The service is switched on and should connect in a moment.',
                    )
                  : context.tr(
                      'android.settings.serviceOffHelp',
                      'Turn on "Subconscious AI device control" under Settings > '
                          'Accessibility. Android shows what the service can do '
                          'before you confirm.',
                    ),
              style: note,
            ),
          AppButtonRow(
            children: <Widget>[
              if (controller.session.isLive)
                OutlinedButton(
                  onPressed: () => unawaited(controller.stopSession()),
                  child: Text(context.tr('android.settings.stopSession', 'Stop session')),
                ),
              FilledButton(
                onPressed: () =>
                    unawaited(controller.openAccessibilitySettings()),
                child: Text(
                  context.tr(
                    'android.settings.openAccessibility',
                    'Open accessibility settings',
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}
