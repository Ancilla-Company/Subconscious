import 'package:flutter/services.dart';

import 'island_placement.dart';
import 'meeting_state.dart';

/// The look the island takes from the app (it runs in its own engine and does
/// not see the app's theme).
final class IslandLook {
  const IslandLook({
    required this.seedColor,
    required this.dark,
    this.monochrome = false,
  });

  static IslandLook? tryFromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final Object? seed = raw['seed'];
    if (seed is! int) return null;
    return IslandLook(
      seedColor: Color(seed),
      dark: raw['dark'] == true,
      monochrome: raw['monochrome'] == true,
    );
  }

  final Color seedColor;
  final bool dark;
  final bool monochrome;

  Map<String, Object?> toMap() => <String, Object?>{
    'seed': seedColor.toARGB32(),
    'dark': dark,
    'monochrome': monochrome,
  };

  @override
  bool operator ==(Object other) =>
      other is IslandLook &&
      other.seedColor == seedColor &&
      other.dark == dark &&
      other.monochrome == monochrome;

  @override
  int get hashCode => Object.hash(seedColor, dark, monochrome);
}

/// What the island window can do on this operating system.
final class IslandCapabilities {
  const IslandCapabilities({
    this.available = false,
    this.hiddenFromCapture = false,
  });

  factory IslandCapabilities.fromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return const IslandCapabilities();
    return IslandCapabilities(
      available: raw['available'] == true,
      hiddenFromCapture: raw['hiddenFromCapture'] == true,
    );
  }

  /// A native island window exists on this platform.
  final bool available;

  /// The window is left out of screenshots and screen recordings.
  final bool hiddenFromCapture;
}

/// What the island's window reports back.
abstract interface class IslandEvents {
  /// The user pressed Record, Stop, Dismiss or Hide, chose a folder or asked for the folder dialog (browse).
  /// Hide and browse are local to the app: they are never sent to the engine.
  void onControl(MeetingControl control);

  /// The user moved the island.
  void onPlacement(IslandPlacement placement);
}

/// The native side of the island: a small always-on-top window that is its
/// own Flutter view (see `island_view.dart`) and takes no part in the main
/// window.
abstract interface class IslandPlatform {
  set events(IslandEvents? value);

  Future<IslandCapabilities> capabilities();

  /// Opens the window (or updates it when it is already open).
  Future<void> show({
    required MeetingState meeting,
    required IslandPlacement placement,
    required IslandLook look,
  });

  /// Pushes a new state to the open window.
  Future<void> update({
    required MeetingState meeting,
    required IslandLook look,
  });

  /// Closes the window and frees its engine.
  Future<void> hide();
}

/// The channel the app talks to the runner on.
const String islandHostChannelName = 'company.ancilla.subconscious/island';

/// The channel the runner and the island's own engine talk on.
const String islandViewChannelName =
    'company.ancilla.subconscious/island_view';

/// The command-line argument that makes the app start as the island's view
/// instead of the app (the runner passes it to the island's engine).
const String islandViewArgument = '--subconscious-island-view';

/// [IslandPlatform] over [islandHostChannelName], which the Windows, macOS
/// and Linux runners implement.
final class MethodChannelIslandPlatform implements IslandPlatform {
  MethodChannelIslandPlatform([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(islandHostChannelName) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;
  IslandEvents? _events;

  @override
  set events(IslandEvents? value) => _events = value;

  Future<Object?> _handle(MethodCall call) async {
    final IslandEvents? events = _events;
    final Object? arguments = call.arguments;
    if (events == null || arguments is! Map<Object?, Object?>) return null;
    switch (call.method) {
      case 'control':
        // Anything that is not a meeting control is ignored.
        final MeetingControl? control = MeetingControl.tryFromMap(arguments);
        if (control != null) events.onControl(control);
      case 'placement':
        events.onPlacement(
          IslandPlacement(
            x: _number(arguments['x']),
            y: _number(arguments['y']),
          ),
        );
    }
    return null;
  }

  static double? _number(Object? value) => value is num ? value.toDouble() : null;

  @override
  Future<IslandCapabilities> capabilities() async {
    try {
      return IslandCapabilities.fromMap(
        await _channel.invokeMethod<Object?>('capabilities'),
      );
    } on MissingPluginException {
      return const IslandCapabilities();
    } on PlatformException {
      return const IslandCapabilities();
    }
  }

  @override
  Future<void> show({
    required MeetingState meeting,
    required IslandPlacement placement,
    required IslandLook look,
  }) => _channel.invokeMethod<void>('show', <String, Object?>{
    'state': meeting.toMap(),
    'placement': placement.toMap(),
    'look': look.toMap(),
  });

  @override
  Future<void> update({
    required MeetingState meeting,
    required IslandLook look,
  }) => _channel.invokeMethod<void>('update', <String, Object?>{
    'state': meeting.toMap(),
    'look': look.toMap(),
  });

  @override
  Future<void> hide() => _channel.invokeMethod<void>('hide');
}
