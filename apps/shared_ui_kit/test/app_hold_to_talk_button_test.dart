import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('press starts, release on the button ends', (tester) async {
    final List<String> events = <String>[];
    await tester.pumpWidget(
      _host(
        AppHoldToTalkButton(
          onHoldStart: () => events.add('start'),
          onHoldEnd: () => events.add('end'),
          onHoldCancel: () => events.add('cancel'),
        ),
      ),
    );
    final Offset center = tester.getCenter(find.byType(AppHoldToTalkButton));
    final TestGesture gesture = await tester.startGesture(center);
    await tester.pump();
    expect(events, <String>['start']);
    await gesture.up();
    await tester.pump();
    expect(events, <String>['start', 'end']);
    await tester.pumpAndSettle();
  });

  testWidgets('releasing far from the button cancels', (tester) async {
    final List<String> events = <String>[];
    await tester.pumpWidget(
      _host(
        AppHoldToTalkButton(
          onHoldStart: () => events.add('start'),
          onHoldEnd: () => events.add('end'),
          onHoldCancel: () => events.add('cancel'),
        ),
      ),
    );
    final Offset center = tester.getCenter(find.byType(AppHoldToTalkButton));
    final TestGesture gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(0, -200));
    await gesture.up();
    await tester.pump();
    expect(events, <String>['start', 'cancel']);
    await tester.pumpAndSettle();
  });

  testWidgets('waves animate while recording and stop afterwards', (
    tester,
  ) async {
    Widget build(bool recording) => _host(
      AppHoldToTalkButton(
        recording: recording,
        onHoldStart: () {},
        onHoldEnd: () {},
        onHoldCancel: () {},
      ),
    );
    await tester.pumpWidget(build(true));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(build(false));
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the face waves while held and shows cancel when dragged off', (
    tester,
  ) async {
    Widget build({bool held = false, bool cancelling = false}) =>
        _host(AppHoldToTalkFace(held: held, cancelling: cancelling));
    await tester.pumpWidget(build());
    expect(tester.hasRunningAnimations, isFalse);
    expect(find.byIcon(Icons.mic_rounded), findsOneWidget);

    await tester.pumpWidget(build(held: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(build(held: true, cancelling: true));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  test('cancel distance is one diameter from the centre', () {
    expect(AppHoldToTalkFace.isCancelDistance(const Offset(32, 32), 64), false);
    expect(AppHoldToTalkFace.isCancelDistance(const Offset(32, 95), 64), false);
    expect(AppHoldToTalkFace.isCancelDistance(const Offset(32, 97), 64), true);
  });

  test('waves are uneven and stay inside the canvas', () {
    // Not a perfect circle: the radius factor differs between angles.
    final Set<double> factors = <double>{
      for (int i = 0; i < 12; i++)
        AppWavePainter.unevenness(i * 0.5, 0.2, 1).roundToDouble() +
            AppWavePainter.unevenness(i * 0.5, 0.2, 1),
    };
    expect(factors.length, greaterThan(3));
    for (double a = 0; a < 6.3; a += 0.1) {
      for (double p = 0; p < 1; p += 0.1) {
        expect(AppWavePainter.unevenness(a, p, 2), inInclusiveRange(0.85, 1.15));
      }
    }
  });
}
