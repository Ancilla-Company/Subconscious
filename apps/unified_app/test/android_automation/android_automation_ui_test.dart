import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/android_automation/android_automation_controller.dart';
import 'package:unified_app/features/android_automation/android_automation_platform.dart';
import 'package:unified_app/features/android_automation/android_automation_settings.dart';
import 'package:unified_app/features/android_automation/android_control_consent.dart';

import 'fake_android_platform.dart';

Widget _app(GlobalKey<NavigatorState> key, Widget home) => MaterialApp(
  navigatorKey: key,
  theme: AppTheme.light(seedColor: AppColors.seed),
  home: Scaffold(body: home),
);

void main() {
  group('consent dialog', () {
    const ControlRequest request = ControlRequest(
      reason: 'Order a coffee',
      minutes: 15,
      maxActions: 200,
    );

    testWidgets('shows the reason and the limits and returns true on Allow', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(key, const SizedBox()));
      final Future<bool> result = showAndroidControlConsent(key, request);
      await tester.pumpAndSettle();

      expect(find.byType(AppDialog), findsOneWidget);
      expect(find.text('Allow device control?'), findsOneWidget);
      expect(find.text('Order a coffee'), findsOneWidget);
      expect(find.textContaining('15 minutes'), findsOneWidget);
      expect(find.textContaining('200 actions'), findsOneWidget);

      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      expect(await result, isTrue);
      expect(find.byType(AppDialog), findsNothing);
    });

    testWidgets("returns false on Don't allow", (WidgetTester tester) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(key, const SizedBox()));
      final Future<bool> result = showAndroidControlConsent(key, request);
      await tester.pumpAndSettle();
      await tester.tap(find.text("Don't allow"));
      await tester.pumpAndSettle();
      expect(await result, isFalse);
    });

    testWidgets('no answer in time counts as no and closes the dialog', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(key, const SizedBox()));
      final Future<bool> result = showAndroidControlConsent(
        key,
        request,
        timeout: const Duration(seconds: 5),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppDialog), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(find.byType(AppDialog), findsNothing);
    });

    testWidgets('a single minute reads naturally', (WidgetTester tester) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(key, const SizedBox()));
      unawaited(
        showAndroidControlConsent(
          key,
          const ControlRequest(reason: 'r', minutes: 1, maxActions: 5),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('1 minute,'), findsOneWidget);
      await tester.tap(find.text("Don't allow"));
      await tester.pumpAndSettle();
    });

    testWidgets('without a navigator the answer is no', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      expect(await showAndroidControlConsent(key, request), isFalse);
    });

    testWidgets('end to end through the controller', (WidgetTester tester) async {
      final GlobalKey<NavigatorState> key = GlobalKey<NavigatorState>();
      final FakeAndroidPlatform platform = FakeAndroidPlatform();
      final AndroidAutomationController controller =
          AndroidAutomationController(
            platform: platform,
            consent: (ControlRequest r) => showAndroidControlConsent(key, r),
          );
      await tester.pumpWidget(_app(key, const SizedBox()));
      await controller.start();
      final Future<Map<String, dynamic>> call = controller.call(
        'request_control',
        <String, dynamic>{'reason': 'Open settings', 'minutes': 5},
      );
      await tester.pumpAndSettle();
      expect(find.text('Open settings'), findsOneWidget);
      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      final Map<String, dynamic> result = await call;
      expect(result['granted'], isTrue);
      expect(platform.started.single['minutes'], 5);
      controller.dispose();
    });
  });

  group('settings entry', () {
    Future<(FakeAndroidPlatform, AndroidAutomationController)> pump(
      WidgetTester tester, {
      bool enabled = true,
      bool connected = true,
    }) async {
      final FakeAndroidPlatform platform = FakeAndroidPlatform(
        enabled: enabled,
        connected: connected,
      );
      final AndroidAutomationController controller =
          AndroidAutomationController(
            platform: platform,
            consent: (ControlRequest r) async => false,
          );
      await controller.start();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(seedColor: AppColors.seed),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AppFormTheme(
                child: AndroidAutomationSettings(controller: controller),
              ),
            ),
          ),
        ),
      );
      return (platform, controller);
    }

    testWidgets('off: says so and opens the accessibility settings', (
      WidgetTester tester,
    ) async {
      final (FakeAndroidPlatform platform, _) = await pump(
        tester,
        enabled: false,
        connected: false,
      );
      expect(find.text('AI device control'), findsOneWidget);
      expect(find.text('Accessibility service is off'), findsOneWidget);
      expect(find.textContaining('AI agent, not an assistive tool'), findsOneWidget);
      expect(find.text('Stop session'), findsNothing);

      await tester.tap(find.text('Open accessibility settings'));
      await tester.pump();
      expect(platform.calls, contains('openAccessibilitySettings'));
    });

    testWidgets('on: the status line follows the service', (
      WidgetTester tester,
    ) async {
      final (FakeAndroidPlatform platform, _) = await pump(tester);
      expect(find.text('Accessibility service is on'), findsOneWidget);

      platform.setService(enabled: true, connected: false);
      await tester.pump();
      expect(find.text('Accessibility service is starting'), findsOneWidget);

      platform.setService(enabled: false, connected: false);
      await tester.pump();
      expect(find.text('Accessibility service is off'), findsOneWidget);
    });

    testWidgets('a live session is shown and can be stopped', (
      WidgetTester tester,
    ) async {
      final (FakeAndroidPlatform platform, _) = await pump(tester);
      platform.listener!.onSessionChanged(
        const AndroidSessionInfo(
          state: 'active',
          reason: 'Order a coffee',
          actionsUsed: 4,
          actionsMax: 200,
        ),
      );
      await tester.pump();
      expect(find.textContaining('Order a coffee'), findsOneWidget);
      expect(find.textContaining('4 of 200 actions'), findsOneWidget);
      await tester.tap(find.text('Stop session'));
      await tester.pump();
      expect(platform.calls, contains('stopSession'));
    });
  });
}
