import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';

EngineLlmProvider _provider() => EngineLlmProvider(
  repository: EngineRepository(
    rest: RestEngineClient(
      baseUri: Uri.parse('http://peer/api/v1/'),
      token: '',
    ),
    socket: PeerEngineSocket(linkProvider: () async => throw StateError('x')),
  ),
);

ToolApprovalRequest _request({bool canRemember = true, bool remote = false}) =>
    ToolApprovalRequest(
      turnId: 't',
      approvalId: 'a1',
      threadUuid: 'th',
      toolName: 'write_filesystem_file',
      arguments: const <String, dynamic>{'path': 'notes.md'},
      operation: 'update',
      remote: remote,
      canRemember: canRemember,
    );

Future<void> _pump(
  WidgetTester tester, {
  required ToolApprovalRequest request,
  ValueChanged<bool>? onDecision,
  VoidCallback? onAlways,
  Brightness brightness = Brightness.light,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: Scaffold(
      body: EngineChatPanel(
        provider: _provider(),
        isComposerEnabled: true,
        minTouchTarget: 48,
        toolApproval: request,
        onToolApproval: onDecision,
        onToolApprovalAlways: onAlways,
      ),
    ),
  ),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  testWidgets('offers Deny, Allow once and Always allow, each doing its own '
      'thing', (tester) async {
    final List<bool> decisions = <bool>[];
    int always = 0;
    await _pump(
      tester,
      request: _request(),
      onDecision: decisions.add,
      onAlways: () => always++,
    );
    expect(find.text('Deny'), findsOneWidget);
    expect(find.text('Allow once'), findsOneWidget);
    expect(find.text('Always allow'), findsOneWidget);
    expect(find.text('Approve once'), findsNothing);

    await tester.tap(find.text('Deny'));
    await tester.tap(find.text('Allow once'));
    expect(decisions, <bool>[false, true]);
    expect(always, 0);
    await tester.tap(find.text('Always allow'));
    expect(always, 1);
    expect(decisions, hasLength(2)); // Always allow is its own answer
  });

  testWidgets('hides Always allow when the engine will not remember the tool', (
    tester,
  ) async {
    await _pump(
      tester,
      request: _request(canRemember: false),
      onDecision: (bool _) {},
      onAlways: () {},
    );
    expect(find.text('Always allow'), findsNothing);
    expect(find.text('Allow once'), findsOneWidget);
    expect(find.text('Deny'), findsOneWidget);
  });

  testWidgets('hides Always allow for an older caller that does not provide '
      'it', (tester) async {
    await _pump(tester, request: _request(), onDecision: (bool _) {});
    expect(find.text('Always allow'), findsNothing);
  });

  testWidgets('with no handler the buttons are disabled, not missing', (
    tester,
  ) async {
    await _pump(tester, request: _request(), onAlways: () {});
    for (final String label in <String>['Deny', 'Allow once', 'Always allow']) {
      final Finder button = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((Widget w) => w is ButtonStyleButton),
      );
      expect(button, findsOneWidget, reason: label);
      expect(tester.widget<ButtonStyleButton>(button).onPressed, isNull);
    }
  });

  for (final Brightness brightness in Brightness.values) {
    testWidgets('all three buttons fit a 360 dp phone (${brightness.name})', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await _pump(
        tester,
        request: _request(remote: true),
        onDecision: (bool _) {},
        onAlways: () {},
        brightness: brightness,
      );
      expect(tester.takeException(), isNull);
      for (final String label in <String>[
        'Deny',
        'Allow once',
        'Always allow',
      ]) {
        final Rect rect = tester.getRect(find.text(label));
        expect(rect.left, greaterThanOrEqualTo(0), reason: label);
        expect(rect.right, lessThanOrEqualTo(360), reason: label);
        expect(rect.bottom, lessThanOrEqualTo(800), reason: label);
      }
    });
  }

  testWidgets('the explanation mentions remembering when it is offered', (
    tester,
  ) async {
    await _pump(
      tester,
      request: _request(),
      onDecision: (bool _) {},
      onAlways: () {},
    );
    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.textContaining('Always allow stops asking'), findsOneWidget);
  });

  testWidgets('the explanation leaves remembering out when it is not offered', (
    tester,
  ) async {
    await _pump(
      tester,
      request: _request(canRemember: false),
      onDecision: (bool _) {},
      onAlways: () {},
    );
    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.textContaining('Always allow stops asking'), findsNothing);
    expect(
      find.textContaining('Allow once runs this call only'),
      findsOneWidget,
    );
  });
}
