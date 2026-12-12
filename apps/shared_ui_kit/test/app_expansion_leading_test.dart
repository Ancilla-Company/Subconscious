import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  group('AppExpansionCard leading', () {
    testWidgets('shows the leading widget before the title', (tester) async {
      await tester.pumpWidget(
        _host(
          AppExpansionCard(
            title: 'Work Jira',
            subtitle: 'MCP server',
            leading: const AppServiceLogo(name: 'Work Jira', size: 32),
            expanded: false,
            onToggle: () {},
            child: const Text('editor'),
          ),
        ),
      );
      final Offset logo = tester.getTopLeft(find.byType(AppServiceLogo));
      final Offset title = tester.getTopLeft(find.text('Work Jira').last);
      expect(logo.dx, lessThan(title.dx));
      expect(tester.getSize(find.byType(AppServiceLogo)), const Size.square(32));
      // The title keeps a gap after the logo and the header still toggles.
      expect(title.dx - tester.getTopRight(find.byType(AppServiceLogo)).dx, greaterThanOrEqualTo(12));
    });

    testWidgets('without a leading widget the layout is unchanged', (tester) async {
      var toggled = 0;
      await tester.pumpWidget(
        _host(
          AppExpansionCard(
            title: 'Plain',
            expanded: false,
            onToggle: () => toggled++,
            child: const Text('editor'),
          ),
        ),
      );
      expect(find.byType(AppServiceLogo), findsNothing);
      await tester.tap(find.text('Plain'));
      expect(toggled, 1);
    });
  });
}
