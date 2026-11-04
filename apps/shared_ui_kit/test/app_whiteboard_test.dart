import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget board, {Size size = const Size(400, 300)}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(width: size.width, height: size.height, child: board),
    ),
  ),
);

void main() {
  group('AppWhiteboardController.fitRect', () {
    test('centres a small rectangle without zooming in past max', () {
      final AppWhiteboardController controller = AppWhiteboardController();
      controller.fitRect(
        const Rect.fromLTWH(0, 0, 200, 100),
        const Size(400, 300),
      );
      expect(controller.scale, 1);
      // The rectangle's centre (100, 50) lands at the viewport centre.
      expect(controller.toScreen(const Offset(100, 50)), const Offset(200, 150));
    });

    test('shrinks a large rectangle to fit, within min', () {
      final AppWhiteboardController controller = AppWhiteboardController();
      controller.fitRect(
        const Rect.fromLTWH(0, 0, 1000, 500),
        const Size(400, 300),
        padding: 32,
      );
      // (400 - 64) / 1000 = 0.336 is the tighter of the two axes.
      expect(controller.scale, closeTo(0.336, 1e-9));
      expect(controller.toScreen(const Offset(500, 250)), const Offset(200, 150));
    });

    test('never goes below min, and ignores empty input', () {
      final AppWhiteboardController controller = AppWhiteboardController();
      controller.fitRect(
        const Rect.fromLTWH(0, 0, 100000, 100000),
        const Size(400, 300),
        min: 0.2,
      );
      expect(controller.scale, 0.2);
      final double before = controller.scale;
      controller.fitRect(Rect.zero, const Size(400, 300));
      controller.fitRect(const Rect.fromLTWH(0, 0, 10, 10), Size.zero);
      expect(controller.scale, before);
    });
  });

  group('AppWhiteboard', () {
    testWidgets('shows its nodes and frames the fit rectangle once', (
      WidgetTester tester,
    ) async {
      final AppWhiteboardController controller = AppWhiteboardController();
      Widget board(Rect fit) => _host(
        AppWhiteboard(
          controller: controller,
          fit: fit,
          children: const <AppWhiteboardNode>[
            AppWhiteboardNode(offset: Offset.zero, child: Text('first')),
            AppWhiteboardNode(offset: Offset(300, 0), child: Text('second')),
          ],
        ),
      );

      await tester.pumpWidget(board(const Rect.fromLTWH(0, 0, 200, 100)));
      await tester.pump();
      expect(find.text('first'), findsOneWidget);
      expect(find.text('second'), findsOneWidget);
      expect(controller.scale, 1);
      expect(controller.offset, const Offset(100, 100));

      // The user pans; rebuilding with the same rectangle must not undo that.
      controller.centerOn(canvas: Offset.zero, screen: const Offset(7, 9));
      await tester.pumpWidget(board(const Rect.fromLTWH(0, 0, 200, 100)));
      await tester.pump();
      expect(controller.offset, const Offset(7, 9));

      // A different rectangle (the diagram changed) frames again.
      await tester.pumpWidget(board(const Rect.fromLTWH(0, 0, 400, 100)));
      await tester.pump();
      expect(controller.toScreen(const Offset(200, 50)), const Offset(200, 150));
    });

    testWidgets('draws edges with labels without throwing', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const AppWhiteboard(
            edges: <AppWhiteboardEdge>[
              AppWhiteboardEdge(
                from: Offset(50, 40),
                to: Offset(250, 40),
                label: 'route == coding',
              ),
              AppWhiteboardEdge(
                from: Offset(250, 40),
                to: Offset(50, 40),
                loop: true,
                dashed: true,
              ),
            ],
            children: <AppWhiteboardNode>[
              AppWhiteboardNode(offset: Offset(0, 0), child: Text('a')),
              AppWhiteboardNode(offset: Offset(200, 0), child: Text('b')),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('a'), findsOneWidget);
    });
  });

  group('AppWhiteboardEdge', () {
    test('a straight edge has its midpoint halfway', () {
      const AppWhiteboardEdge edge = AppWhiteboardEdge(
        from: Offset(0, 0),
        to: Offset(100, 0),
      );
      expect(edge.midpoint, const Offset(50, 0));
    });

    test('a loop edge bows away from the straight line', () {
      const AppWhiteboardEdge edge = AppWhiteboardEdge(
        from: Offset(0, 0),
        to: Offset(0, 200),
        loop: true,
      );
      // Off the line x = 0, and still halfway down.
      expect(edge.midpoint.dx.abs(), greaterThan(20));
      expect(edge.midpoint.dy, closeTo(100, 1e-9));
    });
  });
}
