import 'package:unified_app/features/android_automation/android_automation_platform.dart';

/// A scriptable [AndroidAutomationPlatform] for tests.
final class FakeAndroidPlatform implements AndroidAutomationPlatform {
  FakeAndroidPlatform({
    this.enabled = true,
    this.connected = true,
    this.sdkInt = 35,
  });

  bool enabled;
  bool connected;
  int sdkInt;
  AndroidSessionInfo session = const AndroidSessionInfo();

  final List<(String, Map<String, dynamic>)> executed =
      <(String, Map<String, dynamic>)>[];
  final List<Map<String, dynamic>> started = <Map<String, dynamic>>[];
  final List<String> calls = <String>[];

  /// What [execute] answers, per tool id.
  final Map<String, Map<String, dynamic>> results =
      <String, Map<String, dynamic>>{};

  Map<String, dynamic> startResult = <String, dynamic>{'ok': true};

  AndroidAutomationEvents? _events;
  AndroidAutomationEvents? get listener => _events;

  @override
  set events(AndroidAutomationEvents? value) => _events = value;

  AndroidServiceStatus get currentStatus => AndroidServiceStatus(
    supported: true,
    enabled: enabled,
    connected: connected,
    sdkInt: sdkInt,
    session: session,
  );

  /// Flips the service state and tells the listener, like the device does.
  void setService({required bool enabled, required bool connected}) {
    this.enabled = enabled;
    this.connected = connected;
    _events?.onServiceChanged(currentStatus);
  }

  @override
  Future<AndroidServiceStatus> status() async => currentStatus;

  @override
  Future<void> openAccessibilitySettings() async =>
      calls.add('openAccessibilitySettings');

  @override
  Future<Map<String, dynamic>> execute(
    String tool,
    Map<String, dynamic> arguments,
  ) async {
    executed.add((tool, arguments));
    return results[tool] ?? <String, dynamic>{'ok': true};
  }

  @override
  Future<Map<String, dynamic>> startSession({
    required String reason,
    required int minutes,
    required int maxActions,
  }) async {
    started.add(<String, dynamic>{
      'reason': reason,
      'minutes': minutes,
      'max_actions': maxActions,
    });
    return startResult;
  }

  @override
  Future<void> pauseSession() async => calls.add('pauseSession');

  @override
  Future<void> resumeSession() async => calls.add('resumeSession');

  @override
  Future<void> stopSession() async => calls.add('stopSession');

  @override
  Future<void> requestAttention() async => calls.add('requestAttention');

  @override
  Future<void> clearAttention() async => calls.add('clearAttention');
}
