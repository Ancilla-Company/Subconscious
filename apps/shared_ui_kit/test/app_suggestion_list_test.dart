import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: AppFormTheme(
      child: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

void main() {
  group('AppSuggestionList', () {
    testWidgets('shows a row per item with its title and subtitle', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const AppSuggestionList(
            items: <AppSuggestion>[
              AppSuggestion(
                icon: Icons.description,
                title: 'notes.md',
                subtitle: 'docs',
              ),
              AppSuggestion(icon: Icons.person, title: 'Scout'),
            ],
            onSelected: _noop,
          ),
        ),
      );
      expect(find.text('notes.md'), findsOneWidget);
      expect(find.text('docs'), findsOneWidget);
      expect(find.text('Scout'), findsOneWidget);
    });

    testWidgets('reports the index of the tapped row', (
      WidgetTester tester,
    ) async {
      int? picked;
      await tester.pumpWidget(
        _host(
          AppSuggestionList(
            items: const <AppSuggestion>[
              AppSuggestion(icon: Icons.person, title: 'Alpha'),
              AppSuggestion(icon: Icons.person, title: 'Beta'),
            ],
            onSelected: (int index) => picked = index,
          ),
        ),
      );
      await tester.tap(find.text('Beta'));
      expect(picked, 1);
    });

    testWidgets('caps its height so a long list scrolls', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          AppSuggestionList(
            maxHeight: 80,
            items: <AppSuggestion>[
              for (int i = 0; i < 20; i++)
                AppSuggestion(icon: Icons.person, title: 'Agent $i'),
            ],
            onSelected: _noop,
          ),
        ),
      );
      expect(tester.getSize(find.byType(AppSuggestionList)).height, 80);
      expect(find.byType(ListView), findsOneWidget);
    });
  });
}

void _noop(int _) {}
