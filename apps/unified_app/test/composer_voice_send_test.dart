import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';
import 'package:unified_app/features/voice/voice_controller.dart';
import 'package:unified_app/features/voice/voice_io.dart';

final class _FakeMic implements MicCapture {
  StreamController<Uint8List> pcm = StreamController<Uint8List>();
  int starts = 0;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<Stream<Uint8List>> start({required int sampleRate}) async {
    starts++;
    pcm = StreamController<Uint8List>();
    return pcm.stream;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  /// Some recorded audio, so the recording is not empty.
  void speak() => pcm.add(Uint8List.fromList(<int>[1, 0, 2, 0, 3, 0]));
}

/// The engine: lists the models and transcribes recordings.
final class _FakeEngine {
  _FakeEngine({this.withSpeech = true});

  final bool withSpeech;
  String transcript = 'hello there';
  final List<http.Request> transcriptions = <http.Request>[];

  Future<http.Response> handle(http.Request request) async {
    final String path = request.url.path;
    if (path.endsWith('/models')) {
      return _json(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'chat',
          'name': 'Chat',
          'provider': 'openai',
          'capabilities': <String, dynamic>{'chat': true},
        },
        if (withSpeech)
          <String, dynamic>{
            'id': 'local-speech-to-text',
            'name': 'Moonshine Tiny (on this device)',
            'provider': 'local',
            'capabilities': <String, dynamic>{
              'chat': false,
              'speechToText': true,
            },
          },
      ]);
    }
    if (path.endsWith('/audio/transcriptions')) {
      transcriptions.add(request);
      return _json(<String, dynamic>{'text': transcript});
    }
    if (path.endsWith('/media/limits')) return _json(<String, dynamic>{});
    return http.Response('{}', 404);
  }

  http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: <String, String>{'content-type': 'application/json'},
  );
}

final class _Harness {
  _Harness({bool withSpeech = true})
    : engine = _FakeEngine(withSpeech: withSpeech);

  final _FakeEngine engine;
  final _FakeMic mic = _FakeMic();

  /// Each message the panel tried to send (it starts a new thread with it).
  final List<String> sent = <String>[];

  Widget app() {
    final EngineRepository repository = EngineRepository(
      rest: RestEngineClient(
        baseUri: Uri.parse('http://engine/api/v1/'),
        token: 't',
        client: MockClient(engine.handle),
      ),
      socket: PeerEngineSocket(linkProvider: () async => throw StateError('x')),
    );
    return MaterialApp(
      home: Scaffold(
        body: EngineChatPanel(
          provider: EngineLlmProvider(repository: repository),
          isComposerEnabled: true,
          onMaterializeThreadDraft: (String message) async {
            sent.add(message);
            throw StateError('stop here');
          },
          voiceControllerFactory: (EngineRepository Function() repository) =>
              VoiceController(repository: repository, micFactory: () => mic),
        ),
      ),
    );
  }
}

Finder _field() => find.widgetWithText(TextField, 'Ask anything…');

/// The composer's send / record button, whatever it shows.
Finder _button() => find.byWidgetPredicate(
  (Widget w) =>
      w is Icon &&
      (w.icon == FluentIcons.send_20_regular ||
          w.icon == FluentIcons.mic_20_regular ||
          w.icon == FluentIcons.stop_20_filled),
);

/// Lets the fake engine and microphone answer, then repaints.
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 3; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
}

Future<void> _pump(WidgetTester tester, _Harness harness) async {
  await tester.pumpWidget(harness.app());
  await _settle(tester);
}

/// Holds the button down until the hold is recognised; returns the gesture.
Future<TestGesture> _hold(WidgetTester tester) async {
  final TestGesture gesture = await tester.startGesture(
    tester.getCenter(_button()),
  );
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
  await _settle(tester);
  return gesture;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  testWidgets('without a speech model it is a plain send button', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness(withSpeech: false);
    await _pump(tester, harness);

    expect(find.byIcon(FluentIcons.send_20_regular), findsOneWidget);
    expect(find.byIcon(FluentIcons.mic_20_regular), findsNothing);
    expect(find.byTooltip('Send'), findsOneWidget);
    // Holding it does not record.
    final TestGesture gesture = await _hold(tester);
    await gesture.up();
    await _settle(tester);
    expect(harness.mic.starts, 0);
    // The separate dictation button is gone.
    expect(find.byTooltip('Dictate a message'), findsNothing);
  });

  testWidgets('with a speech model an empty composer shows the microphone', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);

    expect(find.byIcon(FluentIcons.mic_20_regular), findsOneWidget);
    expect(find.byIcon(FluentIcons.send_20_regular), findsNothing);
    expect(find.byTooltip('Dictate a message'), findsNothing);
  });

  testWidgets('typing turns the microphone into the send arrow, and back', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);

    await tester.enterText(_field(), 'h');
    await tester.pump();
    expect(find.byIcon(FluentIcons.send_20_regular), findsOneWidget);
    expect(find.byIcon(FluentIcons.mic_20_regular), findsNothing);
    expect(find.byTooltip('Send (hold to record)'), findsOneWidget);

    await tester.enterText(_field(), '   ');
    await tester.pump();
    expect(find.byIcon(FluentIcons.mic_20_regular), findsOneWidget);

    await tester.enterText(_field(), '');
    await tester.pump();
    expect(find.byIcon(FluentIcons.mic_20_regular), findsOneWidget);
  });

  testWidgets('tap the microphone, speak, tap again: the transcript is sent', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);

    await tester.tap(_button());
    await _settle(tester);
    expect(harness.mic.starts, 1);
    expect(find.byIcon(FluentIcons.stop_20_filled), findsOneWidget);
    expect(find.byTooltip('Stop and send'), findsOneWidget);

    harness.mic.speak();
    await _settle(tester);
    await tester.tap(_button());
    await _settle(tester);

    expect(harness.engine.transcriptions, hasLength(1));
    expect(
      harness.engine.transcriptions.single.url.queryParameters['modelId'],
      'local-speech-to-text',
    );
    // Sent straight away, without waiting for the user to press send.
    expect(harness.sent, <String>['hello there']);
    // This harness makes the send fail; the transcript is then kept in the
    // composer rather than lost, so the user can retry.
    expect(tester.widget<TextField>(_field()).controller!.text, 'hello there');
  });

  testWidgets('holding the microphone records; releasing sends', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);

    final TestGesture gesture = await _hold(tester);
    expect(harness.mic.starts, 1);
    expect(find.byIcon(FluentIcons.stop_20_filled), findsOneWidget);
    harness.mic.speak();
    await _settle(tester);
    await gesture.up();
    await _settle(tester);

    expect(harness.sent, <String>['hello there']);
  });

  testWidgets('holding the send arrow records too, after the typed text', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);
    await tester.enterText(_field(), 'Note to self:');
    await tester.pump();
    expect(find.byIcon(FluentIcons.send_20_regular), findsOneWidget);

    final TestGesture gesture = await _hold(tester);
    expect(harness.mic.starts, 1);
    harness.mic.speak();
    await _settle(tester);
    await gesture.up();
    await _settle(tester);

    expect(harness.sent, <String>['Note to self: hello there']);
  });

  testWidgets('a short tap on the send arrow sends the text, no recording', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);
    await tester.enterText(_field(), 'typed message');
    await tester.pump();

    await tester.tap(_button());
    await _settle(tester);

    expect(harness.mic.starts, 0);
    expect(harness.engine.transcriptions, isEmpty);
    expect(harness.sent, <String>['typed message']);
  });

  testWidgets('dragging off the button before releasing drops the recording', (
    WidgetTester tester,
  ) async {
    final _Harness harness = _Harness();
    await _pump(tester, harness);

    final TestGesture gesture = await _hold(tester);
    harness.mic.speak();
    await _settle(tester);
    await gesture.moveBy(const Offset(-200, -200));
    await gesture.up();
    await _settle(tester);

    expect(harness.engine.transcriptions, isEmpty);
    expect(harness.sent, isEmpty);
    expect(find.byIcon(FluentIcons.mic_20_regular), findsOneWidget);
  });

  testWidgets('an empty transcript sends nothing', (WidgetTester tester) async {
    final _Harness harness = _Harness();
    harness.engine.transcript = '   ';
    await _pump(tester, harness);

    final TestGesture gesture = await _hold(tester);
    harness.mic.speak();
    await _settle(tester);
    await gesture.up();
    await _settle(tester);

    expect(harness.engine.transcriptions, hasLength(1));
    expect(harness.sent, isEmpty);
  });
}
