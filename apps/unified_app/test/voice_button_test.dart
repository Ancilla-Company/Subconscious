import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';
import 'package:unified_app/features/voice/floating/floating_voice_controller.dart';
import 'package:unified_app/features/voice/floating/floating_voice_platform.dart';
import 'package:unified_app/features/voice/floating/voice_overlay_app.dart';
import 'package:unified_app/features/voice/voice_io.dart';

final class _FakeMic implements MicCapture {
  StreamController<Uint8List> pcm = StreamController<Uint8List>();
  int starts = 0;
  bool granted = true;

  @override
  Future<bool> ensurePermission() async => granted;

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

  void speak() => pcm.add(Uint8List.fromList(<int>[1, 0, 2, 0, 3, 0]));
}

final class _FakePlatform implements FloatingVoicePlatform {
  FloatingVoiceEvents? listener;
  bool overlayAllowed = true;
  int settingsOpened = 0;
  final List<FloatingVoiceLook> shown = <FloatingVoiceLook>[];
  int hidden = 0;
  final List<(bool, bool)> states = <(bool, bool)>[];
  final List<String> messages = <String>[];

  @override
  set events(FloatingVoiceEvents? value) => listener = value;

  @override
  Future<bool> canDrawOverlays() async => overlayAllowed;

  @override
  Future<void> openOverlaySettings() async => settingsOpened++;

  @override
  Future<void> show(FloatingVoiceLook look) async => shown.add(look);

  @override
  Future<void> hide() async => hidden++;

  @override
  Future<void> setState({required bool recording, required bool busy}) async =>
      states.add((recording, busy));

  @override
  Future<void> notify(String message) async => messages.add(message);
}

EngineRepository _engine({required bool speech}) => EngineRepository(
  rest: RestEngineClient(
    baseUri: Uri.parse('http://engine/api/v1/'),
    token: 't',
    client: MockClient((http.Request request) async {
      final String path = request.url.path;
      Object body = <String, dynamic>{};
      if (path.endsWith('/models')) {
        body = <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'chat',
            'name': 'Chat',
            'provider': 'openai',
            'capabilities': <String, dynamic>{'chat': true},
          },
          if (speech)
            <String, dynamic>{
              'id': 'stt',
              'name': 'Speech',
              'provider': 'local',
              'capabilities': <String, dynamic>{
                'chat': false,
                'speechToText': true,
              },
            },
        ];
      } else if (path.endsWith('/audio/transcriptions')) {
        body = <String, dynamic>{'text': ' hello there '};
      }
      return http.Response(
        jsonEncode(body),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }),
  ),
  socket: PeerEngineSocket(linkProvider: () async => throw StateError('x')),
);

final class _Harness {
  _Harness({bool speech = true, bool enabled = true})
    : repository = _engine(speech: speech) {
    settings.generalSettings = <String, String>{
      DashboardSettingsController.voiceButtonKey: enabled ? 'true' : 'false',
    };
    controller = FloatingVoiceController(
      settings: settings,
      connection: connection,
      repository: () => repository,
      send: (String text) async => sent.add(text),
      platform: platform,
      micFactory: () => mic,
      isForeground: () => foreground,
      look: (DashboardSettingsController s) => FloatingVoiceLook(
        side: s.voiceButtonSide,
        seedColor: const Color(0xFF0067C0),
        monochrome: false,
        dark: false,
      ),
    );
  }

  final EngineRepository repository;
  final DashboardSettingsController settings = DashboardSettingsController(
    repositoryProvider: () => null,
  );
  final ChangeNotifier connection = ChangeNotifier();
  final _FakePlatform platform = _FakePlatform();
  final _FakeMic mic = _FakeMic();
  final List<String> sent = <String>[];
  bool foreground = true;
  late final FloatingVoiceController controller;

  Future<void> start() async {
    controller.start();
    await settle();
  }

  /// Lets the fake engine, microphone and platform answer.
  Future<void> settle() async {
    for (int i = 0; i < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await controller.settled;
    }
  }

  void dispose() {
    controller.dispose();
    settings.dispose();
    connection.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shown when on, allowed and a speech model exists', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    await h.start();
    expect(h.controller.speechAvailable, isTrue);
    expect(h.platform.shown, hasLength(1));
    expect(h.platform.shown.single.side, AppFloatingSide.right);
    expect(h.controller.showing, isTrue);
  });

  test('not shown without a speech-to-text model', () async {
    final _Harness h = _Harness(speech: false);
    addTearDown(h.dispose);
    await h.start();
    expect(h.controller.speechAvailable, isFalse);
    expect(h.platform.shown, isEmpty);
  });

  test('not shown while switched off', () async {
    final _Harness h = _Harness(enabled: false);
    addTearDown(h.dispose);
    await h.start();
    expect(h.platform.shown, isEmpty);
  });

  test('waits for the overlay permission', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    h.platform.overlayAllowed = false;
    await h.start();
    expect(h.platform.shown, isEmpty);
    expect(h.controller.hasOverlayPermission, isFalse);

    // The user allows it in system settings and comes back to the app.
    h.platform.overlayAllowed = true;
    h.controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await h.settle();
    expect(h.platform.shown, hasLength(1));
  });

  test('turning it on opens the permission page when needed', () async {
    final _Harness h = _Harness(enabled: false);
    addTearDown(h.dispose);
    h.platform.overlayAllowed = false;
    await h.start();
    await h.controller.setEnabled(true);
    await h.settle();
    expect(h.settings.voiceButtonEnabled, isTrue);
    expect(h.platform.settingsOpened, 1);
    expect(h.platform.shown, isEmpty);
  });

  test('not started from the background, then on resume', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    h.foreground = false;
    await h.start();
    expect(h.platform.shown, isEmpty);
    h.foreground = true;
    h.controller.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await h.settle();
    expect(h.platform.shown, hasLength(1));
  });

  test('microphone refused: not shown, reason given', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    h.mic.granted = false;
    await h.start();
    expect(h.platform.shown, isEmpty);
    expect(h.controller.problem, contains('Microphone'));
  });

  test('hold, speak, release: the transcript is sent', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    await h.start();

    h.platform.listener!.onHoldStart();
    await h.settle();
    expect(h.mic.starts, 1);
    expect(h.platform.states.last, (true, false));
    h.mic.speak();
    await h.settle();

    h.platform.listener!.onHoldEnd();
    await h.settle();
    expect(h.sent, <String>['hello there']);
    expect(h.platform.messages, <String>['Sent: hello there']);
    expect(h.platform.states.last, (false, false));
  });

  test('a cancelled hold sends nothing', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    await h.start();

    h.platform.listener!.onHoldStart();
    await h.settle();
    h.mic.speak();
    h.platform.listener!.onHoldCancel();
    await h.settle();
    expect(h.sent, isEmpty);
    expect(h.platform.states.last, (false, false));
  });

  test('turning it off from the notification hides it', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    await h.start();
    h.platform.listener!.onTurnedOff();
    await h.settle();
    expect(h.settings.voiceButtonEnabled, isFalse);
    expect(h.platform.hidden, 1);
    expect(h.controller.showing, isFalse);
  });

  test('changing the side updates the shown button', () async {
    final _Harness h = _Harness();
    addTearDown(h.dispose);
    await h.start();
    await h.settings.updateGeneralSetting(
      DashboardSettingsController.voiceButtonSideKey,
      'Left',
    );
    await h.settle();
    expect(h.platform.shown.last.side, AppFloatingSide.left);
  });

  test('settings: off by default, right side by default', () {
    final DashboardSettingsController settings = DashboardSettingsController(
      repositoryProvider: () => null,
    );
    addTearDown(settings.dispose);
    expect(settings.voiceButtonEnabled, isFalse);
    expect(settings.voiceButtonSide, AppFloatingSide.right);
    settings.generalSettings = const <String, String>{
      DashboardSettingsController.voiceButtonKey: 'true',
      DashboardSettingsController.voiceButtonSideKey: 'Left',
    };
    expect(settings.voiceButtonEnabled, isTrue);
    expect(settings.voiceButtonSide, AppFloatingSide.left);
  });

  test('only the Android app supports it', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(FloatingVoiceController.isSupported, isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(FloatingVoiceController.isSupported, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the overlay draws what the service sends', (
    WidgetTester tester,
  ) async {
    const MethodChannel channel = MethodChannel('test/voice_overlay_view');
    final TestDefaultBinaryMessenger messenger =
        tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      if (call.method == 'ready') {
        return <String, Object?>{
          'look': const FloatingVoiceLook(
            side: AppFloatingSide.right,
            seedColor: Color(0xFF0067C0),
            monochrome: false,
            dark: true,
          ).toMap(),
          'held': false,
          'recording': false,
          'busy': false,
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const VoiceOverlayApp(channel: channel));
    await tester.pump();
    expect(find.byType(AppHoldToTalkFace), findsOneWidget);
    expect(
      tester.widget<AppHoldToTalkFace>(find.byType(AppHoldToTalkFace)).held,
      isFalse,
    );

    // The service reports the finger down.
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('state', <String, Object?>{
          'look': const FloatingVoiceLook(
            side: AppFloatingSide.right,
            seedColor: Color(0xFF0067C0),
            monochrome: false,
            dark: true,
          ).toMap(),
          'held': true,
          'recording': true,
          'busy': false,
        }),
      ),
      (_) {},
    );
    await tester.pump(const Duration(milliseconds: 300));
    final AppHoldToTalkFace face = tester.widget<AppHoldToTalkFace>(
      find.byType(AppHoldToTalkFace),
    );
    expect(face.held, isTrue);
    expect(face.recording, isTrue);
    expect(tester.hasRunningAnimations, isTrue);
  });
}
