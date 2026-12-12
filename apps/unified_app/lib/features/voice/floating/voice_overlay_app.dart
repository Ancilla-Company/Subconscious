import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'floating_voice_platform.dart';

/// Runs the floating voice button inside the Android overlay window.
///
/// This is a separate Flutter engine started by `VoiceOverlayService`. It
/// only draws: the service tracks the touch (in screen coordinates, so the
/// window can grow for the waves mid-hold) and the app does the recording.
void runVoiceOverlay() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const VoiceOverlayApp());
}

/// The state the service sends to the overlay.
final class VoiceOverlayState {
  const VoiceOverlayState({
    this.look,
    this.held = false,
    this.cancelling = false,
    this.recording = false,
    this.busy = false,
  });

  factory VoiceOverlayState.fromMap(Map<Object?, Object?> map) =>
      VoiceOverlayState(
        look: map['look'] is Map<Object?, Object?>
            ? FloatingVoiceLook.fromMap(map['look']! as Map<Object?, Object?>)
            : null,
        held: map['held'] == true,
        cancelling: map['cancelling'] == true,
        recording: map['recording'] == true,
        busy: map['busy'] == true,
      );

  final FloatingVoiceLook? look;
  final bool held;
  final bool cancelling;
  final bool recording;
  final bool busy;
}

final class VoiceOverlayApp extends StatefulWidget {
  const VoiceOverlayApp({
    this.channel = const MethodChannel('subconscious/voice_overlay_view'),
    super.key,
  });

  final MethodChannel channel;

  /// The button's diameter; the service sizes the window from the same value.
  static const double diameter = 60;

  @override
  State<VoiceOverlayApp> createState() => _VoiceOverlayAppState();
}

final class _VoiceOverlayAppState extends State<VoiceOverlayApp> {
  VoiceOverlayState _state = const VoiceOverlayState();

  @override
  void initState() {
    super.initState();
    widget.channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'state' && call.arguments is Map<Object?, Object?>) {
        _apply(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    widget.channel
        .invokeMethod<Map<Object?, Object?>>('ready')
        .then((Map<Object?, Object?>? map) {
          if (map != null) _apply(map);
        })
        .catchError((Object _) {});
  }

  void _apply(Map<Object?, Object?> map) {
    if (!mounted) return;
    setState(() => _state = VoiceOverlayState.fromMap(map));
  }

  @override
  Widget build(BuildContext context) {
    final FloatingVoiceLook? look = _state.look;
    final Color seed = look?.seedColor ?? AppColors.seed;
    final bool monochrome = look?.monochrome ?? false;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      color: Colors.transparent,
      theme: AppTheme.light(seedColor: seed, monochrome: monochrome),
      darkTheme: AppTheme.dark(seedColor: seed, monochrome: monochrome),
      themeMode: (look?.dark ?? false) ? ThemeMode.dark : ThemeMode.light,
      home: Material(
        type: MaterialType.transparency,
        child: Center(
          child: look == null
              ? const SizedBox.shrink()
              : Builder(
                  builder: (BuildContext context) => AppHoldToTalkFace(
                    diameter: VoiceOverlayApp.diameter,
                    held: _state.held,
                    cancelling: _state.cancelling,
                    recording: _state.recording,
                    busy: _state.busy,
                    semanticLabel: context.tr(
                      'voice.holdToTalk',
                      'Hold to talk to Subconscious',
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
