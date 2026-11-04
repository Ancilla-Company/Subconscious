import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';

EngineLlmProvider _provider() {
  final EngineRepository repository = EngineRepository(
    rest: RestEngineClient(
      baseUri: Uri.parse('http://peer/api/v1/'),
      token: '',
    ),
    socket: PeerEngineSocket(linkProvider: () async => throw StateError('x')),
  );
  return EngineLlmProvider(repository: repository);
}

Widget _app() => MaterialApp(
  home: Scaffold(
    body: EngineChatPanel(provider: _provider(), isComposerEnabled: true),
  ),
);

/// The composer's multi-line field, found by its hint.
Finder _field() => find.widgetWithText(TextField, 'Ask anything…');

String _text(WidgetTester tester) =>
    tester.widget<TextField>(_field()).controller!.text;

Future<void> _type(WidgetTester tester, String value) async {
  await tester.tap(_field());
  await tester.pump();
  await tester.enterText(_field(), value);
  await tester.pump();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  group('composer submit shortcut', () {
    testWidgets('Enter sends: it does not add a newline to the field', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app());
      await _type(tester, 'hello');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      // A bare Enter is consumed by the send handler, so the text keeps its
      // single line: no '\n' is inserted the way a plain multi-line field would.
      expect(_text(tester), isNot(contains('\n')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Shift+Enter inserts a newline instead of sending', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app());
      await _type(tester, 'line one');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(_text(tester), 'line one\n');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Ctrl+Enter inserts a newline instead of sending', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app());
      await _type(tester, 'line one');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(_text(tester), 'line one\n');
      expect(tester.takeException(), isNull);
    });
  });
}
