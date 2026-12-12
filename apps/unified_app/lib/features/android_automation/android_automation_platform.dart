import 'package:flutter/services.dart';

/// The state of a control session on the device (the Kotlin `ControlSession`).
final class AndroidSessionInfo {
  const AndroidSessionInfo({
    this.state = 'none',
    this.reason = '',
    this.expiresAtMs = 0,
    this.actionsUsed = 0,
    this.actionsMax = 0,
    this.endReason,
  });

  factory AndroidSessionInfo.fromMap(Object? raw) {
    if (raw is! Map) return const AndroidSessionInfo();
    int number(String key) => raw[key] is num ? (raw[key]! as num).toInt() : 0;
    return AndroidSessionInfo(
      state: raw['state'] is String ? raw['state']! as String : 'none',
      reason: raw['reason'] is String ? raw['reason']! as String : '',
      expiresAtMs: number('expires_at_ms'),
      actionsUsed: number('actions_used'),
      actionsMax: number('actions_max'),
      endReason: raw['end_reason'] is String
          ? raw['end_reason']! as String
          : null,
    );
  }

  /// `none`, `active`, `paused` or `ended`.
  final String state;
  final String reason;
  final int expiresAtMs;
  final int actionsUsed;
  final int actionsMax;
  final String? endReason;

  bool get isLive => state == 'active' || state == 'paused';
}

/// Whether the accessibility service is switched on and running.
final class AndroidServiceStatus {
  const AndroidServiceStatus({
    this.supported = false,
    this.enabled = false,
    this.connected = false,
    this.sdkInt = 0,
    this.session = const AndroidSessionInfo(),
  });

  factory AndroidServiceStatus.fromMap(Object? raw) {
    if (raw is! Map) return const AndroidServiceStatus();
    return AndroidServiceStatus(
      supported: raw['supported'] == true,
      enabled: raw['enabled'] == true,
      connected: raw['connected'] == true,
      sdkInt: raw['sdk_int'] is num ? (raw['sdk_int']! as num).toInt() : 0,
      session: AndroidSessionInfo.fromMap(raw['session']),
    );
  }

  /// The platform has the feature (always true on Android).
  final bool supported;

  /// The user turned the service on in system settings.
  final bool enabled;

  /// The system bound the service; tools can run.
  final bool connected;
  final int sdkInt;
  final AndroidSessionInfo session;
}

/// What the platform tells the controller on its own.
abstract interface class AndroidAutomationEvents {
  void onServiceChanged(AndroidServiceStatus status);
  void onSessionChanged(AndroidSessionInfo session);
}

/// The Android side of the device-control tools: the accessibility service,
/// the control session and the floating island, behind one interface.
abstract interface class AndroidAutomationPlatform {
  set events(AndroidAutomationEvents? value);

  Future<AndroidServiceStatus> status();

  /// Opens the system accessibility settings, where the user turns the
  /// service on.
  Future<void> openAccessibilitySettings();

  /// Runs one tool on the device and returns its JSON result.
  Future<Map<String, dynamic>> execute(
    String tool,
    Map<String, dynamic> arguments,
  );

  /// Starts a control session the user granted.
  Future<Map<String, dynamic>> startSession({
    required String reason,
    required int minutes,
    required int maxActions,
  });

  Future<void> pauseSession();
  Future<void> resumeSession();
  Future<void> stopSession();

  /// Brings the app forward (and posts a notification that opens it) so the
  /// consent dialog is seen.
  Future<void> requestAttention();
  Future<void> clearAttention();
}

/// [AndroidAutomationPlatform] over the `subconscious/automation` channel that
/// the Android `AutomationBridge` serves.
final class MethodChannelAndroidAutomationPlatform
    implements AndroidAutomationPlatform {
  MethodChannelAndroidAutomationPlatform([
    this._channel = const MethodChannel('subconscious/automation'),
  ]) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;
  AndroidAutomationEvents? _events;

  @override
  set events(AndroidAutomationEvents? value) => _events = value;

  Future<Object?> _handle(MethodCall call) async {
    final AndroidAutomationEvents? events = _events;
    if (events == null) return null;
    switch (call.method) {
      case 'serviceChanged':
        events.onServiceChanged(AndroidServiceStatus.fromMap(call.arguments));
      case 'sessionChanged':
        events.onSessionChanged(AndroidSessionInfo.fromMap(call.arguments));
    }
    return null;
  }

  @override
  Future<AndroidServiceStatus> status() async => AndroidServiceStatus.fromMap(
    await _channel.invokeMethod<Object?>('status'),
  );

  @override
  Future<void> openAccessibilitySettings() =>
      _channel.invokeMethod<void>('openSettings');

  @override
  Future<Map<String, dynamic>> execute(
    String tool,
    Map<String, dynamic> arguments,
  ) async => _asMap(
    await _channel.invokeMethod<Object?>('execute', <String, dynamic>{
      'tool': tool,
      'args': arguments,
    }),
  );

  @override
  Future<Map<String, dynamic>> startSession({
    required String reason,
    required int minutes,
    required int maxActions,
  }) async => _asMap(
    await _channel.invokeMethod<Object?>('startSession', <String, dynamic>{
      'reason': reason,
      'minutes': minutes,
      'max_actions': maxActions,
    }),
  );

  @override
  Future<void> pauseSession() => _channel.invokeMethod<void>('pauseSession');

  @override
  Future<void> resumeSession() => _channel.invokeMethod<void>('resumeSession');

  @override
  Future<void> stopSession() => _channel.invokeMethod<void>('stopSession');

  @override
  Future<void> requestAttention() =>
      _channel.invokeMethod<void>('requestAttention');

  @override
  Future<void> clearAttention() => _channel.invokeMethod<void>('clearAttention');

  /// Channel maps come back as `Map<Object?, Object?>`; the engine frames need
  /// string keys all the way down.
  static Map<String, dynamic> _asMap(Object? value) {
    final Object? converted = _plain(value);
    return converted is Map<String, dynamic>
        ? converted
        : <String, dynamic>{
            'ok': false,
            'error': 'internal_error',
            'message': 'The device returned no result.',
          };
  }

  static Object? _plain(Object? value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final MapEntry<Object?, Object?> entry in value.entries)
          '${entry.key}': _plain(entry.value),
      };
    }
    if (value is List) return <Object?>[for (final Object? v in value) _plain(v)];
    return value;
  }
}
