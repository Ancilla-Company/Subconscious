import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../client_tools/local_client_tools.dart';
import 'android_automation_platform.dart';
import 'android_tool_definitions.dart';

/// What the agent asks for in `request_control`.
final class ControlRequest {
  const ControlRequest({
    required this.reason,
    required this.minutes,
    required this.maxActions,
  });

  final String reason;
  final int minutes;
  final int maxActions;
}

/// Asks the user. Returns true only when they allow it.
typedef ControlConsentPresenter = Future<bool> Function(ControlRequest request);

/// The Android device-control tools as a [LocalClientToolProvider].
///
/// It knows whether the accessibility service is switched on and connected,
/// offers the `android` tool group only then (and an empty group otherwise,
/// which removes it on the engine), answers `request_control` with the
/// consent dialog, and sends every other tool to the Kotlin side, which
/// enforces the control session.
final class AndroidAutomationController extends ChangeNotifier
    with WidgetsBindingObserver
    implements LocalClientToolProvider, AndroidAutomationEvents {
  AndroidAutomationController({
    required this.platform,
    required this.consent,
    Duration? consentTimeout,
  }) : consentTimeout =
           consentTimeout ??
           const Duration(seconds: AndroidToolDefinitions.consentTimeoutSeconds);

  /// Whether this build runs on Android and can have the service.
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final AndroidAutomationPlatform platform;
  final ControlConsentPresenter consent;
  final Duration consentTimeout;

  AndroidServiceStatus _status = const AndroidServiceStatus();
  AndroidSessionInfo _session = const AndroidSessionInfo();
  bool _consentOpen = false;
  bool _disposed = false;
  bool _observing = false;

  /// The user switched the service on in system settings.
  bool get enabled => _status.enabled;

  /// The system connected the service: its tools can run.
  bool get connected => _status.connected;
  int get sdkInt => _status.sdkInt;
  AndroidSessionInfo get session => _session;
  bool get consentOpen => _consentOpen;

  @override
  String get group => AndroidToolDefinitions.group;

  @override
  ClientToolGroup get registration =>
      connected ? AndroidToolDefinitions.all : AndroidToolDefinitions.none;

  /// Starts listening to the device and reads its state.
  Future<void> start() async {
    platform.events = this;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
    }
    await refresh();
  }

  /// Reads whether the service is on (the user may have just come back from
  /// system settings).
  Future<void> refresh() async {
    try {
      final AndroidServiceStatus status = await platform.status();
      _apply(status, status.session);
    } on Object catch (error) {
      debugPrint('Could not read the accessibility service state: $error');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  @override
  void onServiceChanged(AndroidServiceStatus status) =>
      _apply(status, status.session);

  @override
  void onSessionChanged(AndroidSessionInfo session) {
    if (_disposed) return;
    _session = session;
    notifyListeners();
  }

  void _apply(AndroidServiceStatus status, AndroidSessionInfo session) {
    if (_disposed) return;
    _status = status;
    _session = session;
    notifyListeners();
  }

  Future<void> openAccessibilitySettings() =>
      platform.openAccessibilitySettings();

  Future<void> pauseSession() => platform.pauseSession();
  Future<void> resumeSession() => platform.resumeSession();
  Future<void> stopSession() => platform.stopSession();

  @override
  Future<Map<String, dynamic>> call(
    String toolId,
    Map<String, dynamic> arguments,
  ) async {
    if (toolId == 'request_control') return _requestControl(arguments);
    if (toolId != 'capabilities' && !connected) return _disabled();
    try {
      return await platform.execute(toolId, arguments);
    } on PlatformException catch (error) {
      return _failure('internal_error', error.message ?? error.code);
    }
  }

  Map<String, dynamic> _disabled() => _failure(
    'accessibility_disabled',
    'The Subconscious accessibility service is not running. Ask the user to '
        'turn it on in Settings > Accessibility.',
  );

  static Map<String, dynamic> _failure(String code, String message) =>
      <String, dynamic>{'ok': false, 'error': code, 'message': message};

  Future<Map<String, dynamic>> _requestControl(
    Map<String, dynamic> arguments,
  ) async {
    final Object? reason = arguments['reason'];
    if (reason is! String || reason.trim().isEmpty) {
      return _failure('invalid_argument', "'reason' is required.");
    }
    final int? minutes = _intArgument(arguments['minutes'], 15, 1, 60);
    final int? maxActions = _intArgument(arguments['max_actions'], 200, 1, 1000);
    if (minutes == null || maxActions == null) {
      return _failure(
        'invalid_argument',
        "'minutes' and 'max_actions' must be whole numbers.",
      );
    }
    if (!connected) return _disabled();
    if (_consentOpen) {
      return <String, dynamic>{
        'ok': true,
        'granted': false,
        'message': 'Another request is waiting for the user.',
      };
    }
    _consentOpen = true;
    notifyListeners();
    final ControlRequest request = ControlRequest(
      reason: reason.trim(),
      minutes: minutes,
      maxActions: maxActions,
    );
    var granted = false;
    try {
      // The dialog is part of the app: bring it forward first.
      unawaited(_quietly(platform.requestAttention));
      granted = await _ask(request).timeout(
        consentTimeout + const Duration(seconds: 2),
        onTimeout: () => false,
      );
    } on Object catch (error) {
      debugPrint('The consent dialog failed: $error');
    } finally {
      _consentOpen = false;
      unawaited(_quietly(platform.clearAttention));
      if (!_disposed) notifyListeners();
    }
    if (!granted) return <String, dynamic>{'ok': true, 'granted': false};
    final Map<String, dynamic> started = await platform.startSession(
      reason: request.reason,
      minutes: request.minutes,
      maxActions: request.maxActions,
    );
    if (started['ok'] != true) return started;
    return <String, dynamic>{
      'ok': true,
      'granted': true,
      'minutes': request.minutes,
      'max_actions': request.maxActions,
    };
  }

  /// Calls the presenter through an `async` function, so the result is always
  /// a plain `Future<bool>` (even when the presenter throws at once, or its
  /// future has a narrower runtime type such as `Future<Never>`).
  Future<bool> _ask(ControlRequest request) async => consent(request);

  static Future<void> _quietly(Future<void> Function() action) async {
    try {
      await action();
    } on Object catch (error) {
      debugPrint('Attention request failed: $error');
    }
  }

  /// A whole number clamped to [min]..[max]; [fallback] when absent; null when
  /// it is not a number.
  static int? _intArgument(Object? value, int fallback, int min, int max) {
    if (value == null) return fallback;
    if (value is bool || value is! num) return null;
    if (value is double && (value.isNaN || value.isInfinite)) return null;
    return value.round().clamp(min, max);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    _observing = false;
    platform.events = null;
    super.dispose();
  }
}
