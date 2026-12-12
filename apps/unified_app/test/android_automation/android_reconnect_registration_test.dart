import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/android_automation/android_automation_controller.dart';
import 'package:unified_app/features/client_tools/local_client_tools.dart';

import 'fake_android_platform.dart';

final class _Socket implements EngineSocket {
  final List<ClientToolGroup> registered = <ClientToolGroup>[];

  @override
  void registerClientTools(List<ClientToolGroup> groups) =>
      registered.addAll(groups);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the android group is registered again on every new engine socket', () async {
    final FakeAndroidPlatform platform = FakeAndroidPlatform();
    final AndroidAutomationController automation = AndroidAutomationController(
      platform: platform,
      consent: (ControlRequest request) async => true,
    );
    await automation.start();
    final LocalClientToolHost host = LocalClientToolHost()..add(automation);

    final _Socket first = _Socket();
    host.attach(first);
    expect(first.registered.single.group, 'android');
    expect(first.registered.single.tools, isNotEmpty);

    // The connection dropped and came back: a new socket gets the group again.
    host.detach();
    final _Socket second = _Socket();
    host.attach(second);
    expect(second.registered.single.group, 'android');
    expect(second.registered.single.tools, isNotEmpty);

    // A change while connected is sent once; the same state is not repeated.
    platform.setService(enabled: false, connected: false);
    expect(second.registered, hasLength(2));
    expect(second.registered.last.tools, isEmpty);
    platform.setService(enabled: false, connected: false);
    expect(second.registered, hasLength(2));

    // A reconnect while the service is off registers the empty group, so the
    // engine knows this client has none.
    host.detach();
    final _Socket third = _Socket();
    host.attach(third);
    expect(third.registered.single.tools, isEmpty);

    host.dispose();
    automation.dispose();
  });
}
