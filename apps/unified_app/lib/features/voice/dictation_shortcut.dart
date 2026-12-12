import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The frame the engine sends for its system-wide shortcut: `down` and `up`
/// of the keys, and `state` with whether it watches them.
const String dictationShortcutFrame = 'dictation.shortcut';

/// What the dictation shortcut drives: the composer's voice message.
abstract interface class DictationShortcutTarget {
  /// A speech-to-text model is there and nothing else is in the way.
  bool get canStartDictation;

  /// Recording, or about to (the microphone is opening).
  bool get isDictating;

  void startDictation();

  /// Stops and sends what was said.
  void finishDictation();
}

/// The press, hold and release rules of the shortcut, like the microphone
/// button:
///
/// * a press starts dictation;
/// * holding it and letting go stops it (hold to talk);
/// * a quick press leaves it running, and the next press stops it.
final class DictationKeyGesture {
  DictationKeyGesture({
    this.holdThreshold = const Duration(milliseconds: 350),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// A press held at least this long is a hold; shorter is a tap.
  final Duration holdThreshold;
  final DateTime Function() _clock;

  bool _pressed = false;
  bool _startedByThisPress = false;
  DateTime? _downAt;

  /// The shortcut went down. True when it was used (and the key is consumed).
  bool down(DictationShortcutTarget target) {
    if (_pressed) return true; // a key repeat, or a second down without an up
    if (target.isDictating) {
      // The second tap: stop. Its release does nothing.
      _pressed = true;
      _startedByThisPress = false;
      target.finishDictation();
      return true;
    }
    if (!target.canStartDictation) return false;
    _pressed = true;
    _startedByThisPress = true;
    _downAt = _clock();
    target.startDictation();
    return true;
  }

  /// The shortcut was released.
  void up(DictationShortcutTarget target) {
    if (!_pressed) return;
    _pressed = false;
    final DateTime? at = _downAt;
    if (_startedByThisPress &&
        at != null &&
        _clock().difference(at) >= holdThreshold) {
      target.finishDictation(); // hold to talk: letting go stops it
    }
    _startedByThisPress = false;
    _downAt = null;
  }

  bool get isPressed => _pressed;
}

/// The keyboard shortcut that starts and stops dictation on desktop:
/// Ctrl+Shift+Space (Cmd+Shift+Space on macOS).
///
/// By default it works while Subconscious is the active window. With the
/// system-wide shortcut on (Settings, Audio) the engine watches the keys in
/// every app and sends `dictation.shortcut` frames; the app then follows only
/// those, so a press is never counted twice.
///
/// Every chat panel registers its composer; the newest one gets the shortcut,
/// so two open panels never record at once.
abstract final class DictationShortcut {
  static final List<DictationShortcutTarget> _targets =
      <DictationShortcutTarget>[];
  static final DictationKeyGesture _gesture = DictationKeyGesture();
  static bool _installed = false;

  /// The engine watches the shortcut system-wide (it said so in a `state`
  /// frame): the in-app handler then only keeps the key from being typed.
  static bool systemWide = false;
  static StreamSubscription<WireFrame>? _frames;
  static EngineSocket? _socket;

  /// Follows the engine's `dictation.shortcut` frames on [socket]. A new
  /// connection starts in-app until the engine says otherwise.
  static void attachSocket(EngineSocket socket) {
    if (identical(_socket, socket)) return;
    unawaited(_frames?.cancel());
    _socket = socket;
    systemWide = false;
    _frames = socket.frames.listen(handleFrame, onError: (Object _) {});
  }

  /// Applies one engine frame (others are ignored).
  static void handleFrame(WireFrame frame) {
    if (frame.type != dictationShortcutFrame) return;
    final Map<String, dynamic> data = frame.data ?? const <String, dynamic>{};
    final Object? action = data['action'];
    if (action == 'state') {
      systemWide = data['enabled'] == true;
      return;
    }
    systemWide = true; // a key event means the engine is watching
    if (_targets.isEmpty) return;
    final DictationShortcutTarget target = _targets.last;
    if (action == 'down') _gesture.down(target);
    if (action == 'up') _gesture.up(target);
  }

  /// Whether this platform has the shortcut (desktop only).
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  static bool get _mac => defaultTargetPlatform == TargetPlatform.macOS;

  /// How the shortcut is written for the user.
  static String get label => _mac ? '⌘⇧Space' : 'Ctrl+Shift+Space';

  static void register(DictationShortcutTarget target) {
    if (!isSupported) return;
    _targets
      ..remove(target)
      ..add(target);
    if (!_installed) {
      HardwareKeyboard.instance.addHandler(_handle);
      _installed = true;
    }
  }

  static void unregister(DictationShortcutTarget target) {
    if (_targets.isNotEmpty && identical(_targets.last, target)) {
      // The panel that was recording is going away: forget the press.
      _gesture.up(_NoTarget.instance);
    }
    _targets.remove(target);
    if (_targets.isEmpty && _installed) {
      HardwareKeyboard.instance.removeHandler(_handle);
      _installed = false;
    }
  }

  /// Whether [event] is the shortcut: Space with Ctrl (Cmd) and Shift.
  static bool matches(KeyEvent event, HardwareKeyboard keyboard) =>
      event.logicalKey == LogicalKeyboardKey.space &&
      (_mac ? keyboard.isMetaPressed : keyboard.isControlPressed) &&
      keyboard.isShiftPressed &&
      !keyboard.isAltPressed;

  static bool _handle(KeyEvent event) {
    if (_targets.isEmpty) return false;
    if (systemWide) {
      // The engine reports the keys; here they are only kept out of the
      // composer, so a held Space is not typed.
      return event is! KeyUpEvent &&
          event.logicalKey == LogicalKeyboardKey.space &&
          (event is KeyRepeatEvent
              ? _gesture.isPressed
              : matches(event, HardwareKeyboard.instance));
    }
    final DictationShortcutTarget target = _targets.last;
    if (event is KeyUpEvent) {
      // The release of Space ends a hold, whatever was let go first.
      if (event.logicalKey == LogicalKeyboardKey.space && _gesture.isPressed) {
        _gesture.up(target);
        return true;
      }
      return false;
    }
    if (event is KeyRepeatEvent) {
      return event.logicalKey == LogicalKeyboardKey.space && _gesture.isPressed;
    }
    if (event is KeyDownEvent && matches(event, HardwareKeyboard.instance)) {
      return _gesture.down(target);
    }
    return false;
  }
}

final class _NoTarget implements DictationShortcutTarget {
  const _NoTarget();
  static const _NoTarget instance = _NoTarget();

  @override
  bool get canStartDictation => false;

  @override
  bool get isDictating => false;

  @override
  void startDictation() {}

  @override
  void finishDictation() {}
}
