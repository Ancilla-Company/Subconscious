import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget child) =>
    MaterialApp(home: Scaffold(body: AppFormTheme(child: child)));

void main() {
  testWidgets('starts collapsed and reveals the child on tap', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const AppDisclosure(title: 'Advanced', child: Text('hidden field')),
      ),
    );
    // The child is not laid out while collapsed.
    expect(find.text('hidden field'), findsNothing);

    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    expect(find.text('hidden field'), findsOneWidget);

    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    expect(find.text('hidden field'), findsNothing);
  });

  testWidgets('can start open, and reports each toggle', (
    WidgetTester tester,
  ) async {
    final List<bool> changes = <bool>[];
    await tester.pumpWidget(
      _host(
        AppDisclosure(
          title: 'Advanced',
          subtitle: 'Fields most users do not need.',
          initiallyExpanded: true,
          onExpansionChanged: changes.add,
          child: const Text('a field'),
        ),
      ),
    );
    expect(find.text('a field'), findsOneWidget);
    expect(find.text('Fields most users do not need.'), findsOneWidget);
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    expect(changes, <bool>[false, true]);
  });

  testWidgets('disabled cannot be toggled', (WidgetTester tester) async {
    bool toggled = false;
    await tester.pumpWidget(
      _host(
        AppDisclosure(
          title: 'Advanced',
          enabled: false,
          onExpansionChanged: (_) => toggled = true,
          child: const Text('a field'),
        ),
      ),
    );
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    expect(toggled, isFalse);
  });
}
