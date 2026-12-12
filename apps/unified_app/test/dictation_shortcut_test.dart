import 'dart:typed_data';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/voice/dictation_shortcut.dart';
import 'package:unified_app/features/voice/earcons.dart';
import 'package:unified_app/features/voice/voice_io.dart';

/// A composer that records what the shortcut asked of it.
final class _Composer implements DictationShortcutTarget {
  bool ready = true;
  bool recording = false;
  final List<String> calls = <String>[];

  @override
  bool get canStartDictation => ready && !recording;

  @override
  bool get isDictating => recording;

  @override
  void startDictation() {
    calls.add('start');
    recording = true;
  }

  @override
  void finishDictation() {
    calls.add('finish');
    recording = false;
  }
}

final class _Player implements ClipPlayer {
  final List<Uint8List> played = <Uint8List>[];

  @override
  Future<void> play(Uint8List bytes, String mediaType) async => played.add(bytes);

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('with the system-wide shortcut on, the engine\'s key frames drive the '
      'composer', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final _Composer composer = _Composer();
    DictationShortcut.register(composer);
    addTearDown(() {
      DictationShortcut.unregister(composer);
      DictationShortcut.systemWide = false;
      debugDefaultTargetPlatformOverride = null;
    });
    DictationShortcut.handleFrame(
      const WireFrame(
        type: dictationShortcutFrame,
        data: <String, dynamic>{'action': 'state', 'enabled': true},
      ),
    );
    expect(DictationShortcut.systemWide, isTrue);
    DictationShortcut.handleFrame(
      const WireFrame(
        type: dictationShortcutFrame,
        data: <String, dynamic>{'action': 'down'},
      ),
    );
    expect(composer.calls, <String>['start']);
    DictationShortcut.handleFrame(
      const WireFrame(
        type: dictationShortcutFrame,
        data: <String, dynamic>{'action': 'up'},
      ),
    );
    // A quick press: it keeps recording until the next press.
    expect(composer.calls, <String>['start']);
    DictationShortcut.handleFrame(
      const WireFrame(type: 'meeting.state', data: <String, dynamic>{}),
    );
    expect(composer.calls, <String>['start']);
  });

  late DateTime now;
  late DictationKeyGesture gesture;
  late _Composer composer;

  setUp(() {
    now = DateTime(2026, 12, 6, 9);
    gesture = DictationKeyGesture(clock: () => now);
    composer = _Composer();
  });

  test('holding the shortcut talks until it is let go', () {
    expect(gesture.down(composer), isTrue);
    now = now.add(const Duration(seconds: 2));
    gesture.up(composer);
    expect(composer.calls, <String>['start', 'finish']);
  });

  test('a quick press starts it, and the next press stops it', () {
    gesture.down(composer);
    now = now.add(const Duration(milliseconds: 120));
    gesture.up(composer);
    expect(composer.calls, <String>['start']);
    expect(composer.recording, isTrue);
    now = now.add(const Duration(seconds: 5));
    gesture.down(composer);
    expect(composer.calls, <String>['start', 'finish']);
    now = now.add(const Duration(seconds: 2)); // held on the second press
    gesture.up(composer);
    expect(composer.calls, <String>['start', 'finish']); // not started again
  });

  test('key repeats while held do nothing', () {
    gesture.down(composer);
    expect(gesture.down(composer), isTrue);
    expect(gesture.down(composer), isTrue);
    expect(composer.calls, <String>['start']);
  });

  test('without a speech model the shortcut is not used', () {
    composer.ready = false;
    expect(gesture.down(composer), isFalse);
    gesture.up(composer);
    expect(composer.calls, isEmpty);
  });

  test('the start sound rises and the stop sound falls, and both play', () async {
    final _Player player = _Player();
    final ToneEarcons earcons = ToneEarcons(playerFactory: () => player);
    await earcons.started();
    await earcons.stopped();
    await Future<void>.delayed(Duration.zero);
    expect(player.played, <Uint8List>[
      ToneEarcons.startClip,
      ToneEarcons.stopClip,
    ]);
    expect(ToneEarcons.startClip, isNot(equals(ToneEarcons.stopClip)));
    expect(ToneEarcons.startClip.length, ToneEarcons.stopClip.length);
    // 70 + 15 + 70 ms at 24 kHz, 16-bit, plus the 44 byte header.
    expect(ToneEarcons.startClip.length, 44 + (1680 + 360 + 1680) * 2);
  });

  test('a sound that cannot play never blocks dictation', () async {
    final ToneEarcons earcons = ToneEarcons(
      playerFactory: () => throw StateError('no audio device'),
    );
    await earcons.started();
    await earcons.stopped();
  });
}
