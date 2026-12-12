import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// What the floating button looks like and where it sits.
final class FloatingVoiceLook {
  const FloatingVoiceLook({
    required this.side,
    required this.seedColor,
    required this.monochrome,
    required this.dark,
  });

  final AppFloatingSide side;

  /// The app's accent, so the overlay is themed like the app.
  final Color seedColor;
  final bool monochrome;
  final bool dark;

  Map<String, Object> toMap() => <String, Object>{
    'side': side.name,
    'seedColor': seedColor.toARGB32(),
    'monochrome': monochrome,
    'dark': dark,
  };

  static FloatingVoiceLook fromMap(Map<Object?, Object?> map) =>
      FloatingVoiceLook(
        side: map['side'] == 'left'
            ? AppFloatingSide.left
            : AppFloatingSide.right,
        seedColor: Color((map['seedColor'] as int?) ?? 0xFF000000),
        monochrome: map['monochrome'] == true,
        dark: map['dark'] == true,
      );

  @override
  bool operator ==(Object other) =>
      other is FloatingVoiceLook &&
      other.side == side &&
      other.seedColor == seedColor &&
      other.monochrome == monochrome &&
      other.dark == dark;

  @override
  int get hashCode => Object.hash(side, seedColor, monochrome, dark);
}

/// Events from the floating button, which tracks the touch itself.
abstract interface class FloatingVoiceEvents {
  void onHoldStart();
  void onHoldEnd();
  void onHoldCancel();

  /// The user turned the button off from its notification.
  void onTurnedOff();

  /// The button went away without being hidden (the system stopped it).
  void onOverlayClosed();
}

/// The Android side of the floating button: the "display over other apps"
/// permission, the foreground service that shows the button over every app,
/// and the button's state.
abstract interface class FloatingVoicePlatform {
  set events(FloatingVoiceEvents? value);

  Future<bool> canDrawOverlays();

  /// Opens the system page where the user allows drawing over other apps.
  Future<void> openOverlaySettings();

  /// Shows the button (or updates its look when it is already shown).
  Future<void> show(FloatingVoiceLook look);
  Future<void> hide();

  /// [recording]: the microphone is capturing. [busy]: the recording is being
  /// transcribed and sent.
  Future<void> setState({required bool recording, required bool busy});

  /// A short system message, for feedback while another app is in front.
  Future<void> notify(String message);
}

/// [FloatingVoicePlatform] over the `subconscious/voice_overlay` channel that
/// `MainActivity` registers.
final class MethodChannelFloatingVoicePlatform
    implements FloatingVoicePlatform {
  MethodChannelFloatingVoicePlatform([
    this._channel = const MethodChannel('subconscious/voice_overlay'),
  ]) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;
  FloatingVoiceEvents? _events;

  @override
  set events(FloatingVoiceEvents? value) => _events = value;

  Future<Object?> _handle(MethodCall call) async {
    final FloatingVoiceEvents? events = _events;
    if (events == null) return null;
    switch (call.method) {
      case 'holdStart':
        events.onHoldStart();
      case 'holdEnd':
        events.onHoldEnd();
      case 'holdCancel':
        events.onHoldCancel();
      case 'turnedOff':
        events.onTurnedOff();
      case 'overlayClosed':
        events.onOverlayClosed();
    }
    return null;
  }

  @override
  Future<bool> canDrawOverlays() async =>
      await _channel.invokeMethod<bool>('canDrawOverlays') ?? false;

  @override
  Future<void> openOverlaySettings() =>
      _channel.invokeMethod<void>('openOverlaySettings');

  @override
  Future<void> show(FloatingVoiceLook look) =>
      _channel.invokeMethod<void>('show', look.toMap());

  @override
  Future<void> hide() => _channel.invokeMethod<void>('hide');

  @override
  Future<void> setState({required bool recording, required bool busy}) =>
      _channel.invokeMethod<void>('setState', <String, bool>{
        'recording': recording,
        'busy': busy,
      });

  @override
  Future<void> notify(String message) =>
      _channel.invokeMethod<void>('notify', <String, String>{
        'message': message,
      });
}
