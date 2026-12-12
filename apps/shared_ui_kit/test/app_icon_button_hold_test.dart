import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _app(Widget child, {TargetPlatform platform = TargetPlatform.windows}) =>
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.windows,
    TargetPlatform.android,
  ]) {
    group('AppIconButton hold (${platform.name})', () {
      testWidgets('a short press calls onPressed only', (
        WidgetTester tester,
      ) async {
        final List<String> log = <String>[];
        await tester.pumpWidget(
          _app(
            AppIconButton(
              icon: Icons.send,
              tooltip: 'Send',
              onPressed: () => log.add('press'),
              onLongPressStart: (_) => log.add('start'),
              onLongPressEnd: (_) => log.add('end'),
            ),
            platform: platform,
          ),
        );
        await tester.tap(find.byType(AppIconButton));
        await tester.pumpAndSettle();
        expect(log, <String>['press']);
      });

      testWidgets('holding calls start, releasing calls end, never onPressed', (
        WidgetTester tester,
      ) async {
        final List<String> log = <String>[];
        await tester.pumpWidget(
          _app(
            AppIconButton(
              icon: Icons.send,
              tooltip: 'Send',
              onPressed: () => log.add('press'),
              onLongPressStart: (_) => log.add('start'),
              onLongPressEnd: (_) => log.add('end'),
            ),
            platform: platform,
          ),
        );
        final TestGesture gesture = await tester.startGesture(
          tester.getCenter(find.byType(AppIconButton)),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        expect(log, <String>['start']);
        // On a touch platform the tooltip would normally take the hold.
        expect(find.byType(Tooltip), findsOneWidget);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(log, <String>['start', 'end']);
      });
    });
  }

  testWidgets('the tooltip still shows on hover and names the button', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _app(
        AppIconButton(
          icon: Icons.send,
          tooltip: 'Send',
          onPressed: () {},
          onLongPressStart: (_) {},
        ),
      ),
    );
    expect(find.byTooltip('Send'), findsOneWidget);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(AppIconButton)));
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('a disabled holdable button ignores holds', (
    WidgetTester tester,
  ) async {
    final List<String> log = <String>[];
    await tester.pumpWidget(
      _app(
        AppIconButton(
          icon: Icons.send,
          tooltip: 'Send',
          onPressed: null,
          onLongPressStart: (_) => log.add('start'),
          onLongPressEnd: (_) => log.add('end'),
        ),
      ),
    );
    await tester.longPress(find.byType(AppIconButton));
    await tester.pumpAndSettle();
    expect(log, isEmpty);
  });
}
