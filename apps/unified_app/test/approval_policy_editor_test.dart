import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/tools/presentation/approval_policy_editor.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('choosing Off for Delete reports a changed policy', (
    WidgetTester tester,
  ) async {
    ApprovalPolicy? changed;
    await tester.pumpWidget(
      _host(
        ApprovalPolicyEditor(
          policy: const ApprovalPolicy(),
          remembered: const <RememberedPermission>[],
          onChanged: (ApprovalPolicy value) => changed = value,
        ),
      ),
    );
    // Delete is the last row, so its Off segment is the last "Off".
    await tester.tap(find.text('Off').last);
    await tester.pump();
    expect(changed, isNotNull);
    expect(changed!.delete, ToolPolicy.off);
    expect(changed!.create, ToolPolicy.ask);
  });

  testWidgets('lists remembered tools and revokes one', (
    WidgetTester tester,
  ) async {
    RememberedPermission? revoked;
    await tester.pumpWidget(
      _host(
        ApprovalPolicyEditor(
          policy: const ApprovalPolicy(),
          remembered: const <RememberedPermission>[
            RememberedPermission(tool: 'run_command', operation: 'update'),
          ],
          onChanged: (_) {},
          onRevoke: (RememberedPermission item) => revoked = item,
        ),
      ),
    );
    expect(find.text('run_command'), findsOneWidget);
    await tester.tap(find.byTooltip('Stop always allowing run_command'));
    expect(revoked?.tool, 'run_command');
  });

  testWidgets('shows a loading bar until remembered tools arrive', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        ApprovalPolicyEditor(policy: const ApprovalPolicy(), onChanged: (_) {}),
      ),
    );
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
