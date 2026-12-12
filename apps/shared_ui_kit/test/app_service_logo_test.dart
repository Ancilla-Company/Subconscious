import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// A valid 1x1 transparent PNG.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: Center(child: child)));

void main() {
  group('AppServiceLogo', () {
    testWidgets('shows the first letter of the name when there is no image', (
      tester,
    ) async {
      await tester.pumpWidget(_host(const AppServiceLogo(name: 'work jira')));
      expect(find.text('W'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(
        tester.getSize(find.byType(AppServiceLogo)),
        const Size.square(36),
      );
    });

    testWidgets('shows an icon when the name has no letter or digit', (
      tester,
    ) async {
      await tester.pumpWidget(_host(const AppServiceLogo(name: '— –')));
      expect(find.byType(Icon), findsOneWidget);
    });

    testWidgets('shows the image once it has loaded', (tester) async {
      await tester.pumpWidget(
        _host(AppServiceLogo(name: 'GitHub', image: MemoryImage(_png), size: 48)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.getSize(find.byType(AppServiceLogo)), const Size.square(48));
    });

    testWidgets('falls back to the placeholder when the image fails to load', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          AppServiceLogo(
            name: 'Notion',
            image: MemoryImage(Uint8List.fromList(<int>[1, 2, 3])),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('N'), findsOneWidget);
    });

    testWidgets('is labelled for screen readers', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(const AppServiceLogo(name: 'Linear')));
      expect(find.bySemanticsLabel('Linear logo'), findsOneWidget);
      handle.dispose();
    });

    test('initialOf skips punctuation and upper-cases', () {
      expect(AppServiceLogo.initialOf('  ·acme'), 'A');
      expect(AppServiceLogo.initialOf('42 things'), '4');
      expect(AppServiceLogo.initialOf(''), isNull);
    });
  });
}
