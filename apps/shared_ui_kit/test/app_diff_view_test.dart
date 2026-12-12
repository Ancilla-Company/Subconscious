import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _app(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(body: AppFormTheme(child: child)),
    );

const String _diff = '@@ -1,3 +1,3 @@\n one\n-two\n+2\n three';

void main() {
  group('parseUnifiedDiff', () {
    test('numbers context, removed and added lines', () {
      final List<AppDiffLine> lines = parseUnifiedDiff(_diff);
      expect(lines.map((AppDiffLine l) => l.kind), <AppDiffLineKind>[
        AppDiffLineKind.hunk,
        AppDiffLineKind.context,
        AppDiffLineKind.removed,
        AppDiffLineKind.added,
        AppDiffLineKind.context,
      ]);
      expect(lines[2].text, 'two');
      expect(lines[2].oldNumber, 2);
      expect(lines[2].newNumber, isNull);
      expect(lines[3].newNumber, 2);
      expect(lines[4].oldNumber, 3);
      expect(lines[4].newNumber, 3);
    });

    test('a created file starts at line 1 and file headers are skipped', () {
      final List<AppDiffLine> lines = parseUnifiedDiff(
        '--- a\n+++ b\n@@ -0,0 +1,2 @@\n+a\n+b\n\\ No newline at end of file',
      );
      expect(lines.length, 3);
      expect(lines[1].newNumber, 1);
      expect(lines[2].newNumber, 2);
    });
  });

  group('AppDiffView', () {
    testWidgets('shows lines with markers and announces their kind', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          AppDiffView(
            lines: parseUnifiedDiff(_diff),
            title: 'notes.txt',
            subtitle: 'Changes made by write file',
          ),
        ),
      );
      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('+'), findsOneWidget);
      expect(find.text('−'), findsOneWidget);
      expect(find.bySemanticsLabel('Added line 2: 2'), findsOneWidget);
      expect(find.bySemanticsLabel('Removed line 2: two'), findsOneWidget);
      expect(find.bySemanticsLabel('Unchanged line 1: one'), findsOneWidget);
      expect(find.bySemanticsLabel('Changes from line 1'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('uses the theme colours in light and dark', (tester) async {
      for (final Brightness brightness in Brightness.values) {
        await tester.pumpWidget(
          _app(
            AppDiffView(lines: parseUnifiedDiff(_diff), title: 't'),
            brightness: brightness,
          ),
        );
        final ColorScheme colors = Theme.of(
          tester.element(find.byType(AppDiffView)),
        ).colorScheme;
        final Iterable<Color> fills = tester
            .widgetList<ColoredBox>(find.byType(ColoredBox))
            .map((ColoredBox box) => box.color);
        expect(fills, contains(colors.primaryContainer));
        expect(fills, contains(colors.errorContainer));
      }
    });

    testWidgets('close button and Escape call onClose', (tester) async {
      int closed = 0;
      await tester.pumpWidget(
        _app(
          AppDiffView(
            lines: parseUnifiedDiff(_diff),
            title: 't',
            autofocus: true,
            onClose: () => closed++,
          ),
        ),
      );
      await tester.tap(find.byTooltip('Close changes'));
      expect(closed, 1);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(closed, 2);
    });

    testWidgets('keys scroll a long diff', (tester) async {
      final String long = <String>[
        '@@ -0,0 +1,400 @@',
        for (int i = 0; i < 400; i++) '+line $i',
      ].join('\n');
      await tester.pumpWidget(
        _app(
          AppDiffView(
            lines: parseUnifiedDiff(long),
            title: 't',
            autofocus: true,
          ),
        ),
      );
      await tester.pump();
      final ScrollableState scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).last,
      );
      expect(scrollable.position.pixels, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pump();
      expect(scrollable.position.pixels, greaterThan(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      for (int i = 0; i < 10; i++) {
        await tester.pump();
      }
      expect(
        scrollable.position.pixels,
        scrollable.position.maxScrollExtent,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(scrollable.position.pixels, 0);
    });

    testWidgets('a truncated diff says so', (tester) async {
      await tester.pumpWidget(
        _app(
          AppDiffView(
            lines: parseUnifiedDiff(_diff),
            title: 't',
            truncated: true,
          ),
        ),
      );
      expect(find.textContaining('too large to show in full'), findsOneWidget);
    });
  });
}
