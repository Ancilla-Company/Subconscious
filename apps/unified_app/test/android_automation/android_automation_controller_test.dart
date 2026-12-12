import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/android_automation/android_automation_controller.dart';
import 'package:unified_app/features/android_automation/android_automation_platform.dart';

import 'fake_android_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeAndroidPlatform platform;
  late List<ControlRequest> asked;
  late bool answer;
  late AndroidAutomationController controller;

  Future<void> make({bool enabled = true, bool connected = true}) async {
    platform = FakeAndroidPlatform(enabled: enabled, connected: connected);
    asked = <ControlRequest>[];
    answer = true;
    controller = AndroidAutomationController(
      platform: platform,
      consent: (ControlRequest request) async {
        asked.add(request);
        return answer;
      },
    );
    await controller.start();
  }

  tearDown(() => controller.dispose());

  test('offers the android group only while the service is connected', () async {
    await make();
    expect(controller.group, 'android');
    expect(controller.registration.tools, isNotEmpty);
    expect(controller.registration.group, 'android');

    int notified = 0;
    controller.addListener(() => notified++);
    platform.setService(enabled: false, connected: false);
    expect(controller.registration.tools, isEmpty);
    expect(controller.registration.group, 'android');
    expect(notified, 1);

    platform.setService(enabled: true, connected: false);
    expect(controller.enabled, isTrue);
    expect(controller.registration.tools, isEmpty, reason: 'not connected yet');

    platform.setService(enabled: true, connected: true);
    expect(controller.registration.tools, isNotEmpty);
  });

  test('starts without the group when the service is off', () async {
    await make(enabled: false, connected: false);
    expect(controller.connected, isFalse);
    expect(controller.registration.tools, isEmpty);
  });

  test('refresh reads the state again (the user came back from settings)', () async {
    await make(enabled: false, connected: false);
    platform
      ..enabled = true
      ..connected = true;
    await controller.refresh();
    expect(controller.connected, isTrue);
    expect(controller.registration.tools, isNotEmpty);
  });

  test('tools are forwarded to the device and the result is returned', () async {
    await make();
    platform.results['get_screen'] = <String, dynamic>{
      'ok': true,
      'observation': <String, dynamic>{'package': 'com.example'},
    };
    final Map<String, dynamic> result = await controller.call(
      'get_screen',
      <String, dynamic>{'max_nodes': 50},
    );
    expect(result['ok'], isTrue);
    expect(
      (result['observation'] as Map<String, dynamic>)['package'],
      'com.example',
    );
    expect(platform.executed.single.$1, 'get_screen');
    expect(platform.executed.single.$2, <String, dynamic>{'max_nodes': 50});
  });

  test('media from the device is passed through untouched', () async {
    await make();
    platform.results['screenshot'] = <String, dynamic>{
      'ok': true,
      'media': <dynamic>[
        <String, dynamic>{
          'kind': 'image',
          'mime': 'image/jpeg',
          'width': 10,
          'height': 20,
          'data': 'AAAA',
        },
      ],
    };
    final Map<String, dynamic> result = await controller.call(
      'screenshot',
      const <String, dynamic>{},
    );
    final List<dynamic> media = result['media'] as List<dynamic>;
    expect((media.single as Map<String, dynamic>)['mime'], 'image/jpeg');
  });

  test('a disabled service answers accessibility_disabled, capabilities still works', () async {
    await make(enabled: false, connected: false);
    final Map<String, dynamic> tap = await controller.call(
      'tap',
      <String, dynamic>{'x': 1, 'y': 2},
    );
    expect(tap['ok'], isFalse);
    expect(tap['error'], 'accessibility_disabled');
    expect(platform.executed, isEmpty);

    final Map<String, dynamic> request = await controller.call(
      'request_control',
      <String, dynamic>{'reason': 'x'},
    );
    expect(request['error'], 'accessibility_disabled');
    expect(asked, isEmpty);

    await controller.call('capabilities', const <String, dynamic>{});
    expect(platform.executed.single.$1, 'capabilities');
  });

  group('request_control', () {
    test('granted: asks with the limits, starts the session, returns granted', () async {
      await make();
      final Map<String, dynamic> result = await controller.call(
        'request_control',
        <String, dynamic>{
          'reason': '  Book a table  ',
          'minutes': 20,
          'max_actions': 50,
        },
      );
      expect(result, <String, dynamic>{
        'ok': true,
        'granted': true,
        'minutes': 20,
        'max_actions': 50,
      });
      expect(asked.single.reason, 'Book a table');
      expect(asked.single.minutes, 20);
      expect(asked.single.maxActions, 50);
      expect(platform.started.single, <String, dynamic>{
        'reason': 'Book a table',
        'minutes': 20,
        'max_actions': 50,
      });
      expect(platform.calls, containsAllInOrder(<String>[
        'requestAttention',
        'clearAttention',
      ]));
      expect(controller.consentOpen, isFalse);
    });

    test('defaults and clamping follow the contract', () async {
      await make();
      await controller.call('request_control', <String, dynamic>{'reason': 'a'});
      expect(platform.started.last['minutes'], 15);
      expect(platform.started.last['max_actions'], 200);
      await controller.call('request_control', <String, dynamic>{
        'reason': 'a',
        'minutes': 500,
        'max_actions': 0,
      });
      expect(platform.started.last['minutes'], 60);
      expect(platform.started.last['max_actions'], 1);
    });

    test('denied: granted false and no session is started', () async {
      await make();
      answer = false;
      final Map<String, dynamic> result = await controller.call(
        'request_control',
        <String, dynamic>{'reason': 'x'},
      );
      expect(result, <String, dynamic>{'ok': true, 'granted': false});
      expect(platform.started, isEmpty);
    });

    test('invalid arguments are rejected before the user is asked', () async {
      await make();
      for (final Map<String, dynamic> args in <Map<String, dynamic>>[
        <String, dynamic>{},
        <String, dynamic>{'reason': '   '},
        <String, dynamic>{'reason': 5},
        <String, dynamic>{'reason': 'x', 'minutes': 'ten'},
        <String, dynamic>{'reason': 'x', 'max_actions': true},
      ]) {
        final Map<String, dynamic> result = await controller.call(
          'request_control',
          args,
        );
        expect(result['ok'], isFalse, reason: '$args');
        expect(result['error'], 'invalid_argument', reason: '$args');
      }
      expect(asked, isEmpty);
    });

    test('a failure to start the session is reported', () async {
      await make();
      platform.startResult = <String, dynamic>{
        'ok': false,
        'error': 'accessibility_disabled',
      };
      final Map<String, dynamic> result = await controller.call(
        'request_control',
        <String, dynamic>{'reason': 'x'},
      );
      expect(result['ok'], isFalse);
      expect(result['error'], 'accessibility_disabled');
    });

    test('a second request while the dialog is open does not stack dialogs', () async {
      platform = FakeAndroidPlatform();
      final Completer<bool> gate = Completer<bool>();
      int shown = 0;
      controller = AndroidAutomationController(
        platform: platform,
        consent: (ControlRequest request) {
          shown++;
          return gate.future;
        },
      );
      await controller.start();
      final Future<Map<String, dynamic>> first = controller.call(
        'request_control',
        <String, dynamic>{'reason': 'one'},
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.consentOpen, isTrue);
      final Map<String, dynamic> second = await controller.call(
        'request_control',
        <String, dynamic>{'reason': 'two'},
      );
      expect(second['granted'], isFalse);
      expect(shown, 1);
      gate.complete(true);
      expect((await first)['granted'], isTrue);
    });

    test('a dialog that never answers counts as no', () async {
      platform = FakeAndroidPlatform();
      controller = AndroidAutomationController(
        platform: platform,
        consentTimeout: Duration.zero,
        consent: (ControlRequest request) => Completer<bool>().future,
      );
      await controller.start();
      final Map<String, dynamic> result = await controller.call(
        'request_control',
        <String, dynamic>{'reason': 'x'},
      ).timeout(const Duration(seconds: 10));
      expect(result['granted'], isFalse);
      expect(platform.started, isEmpty);
    });

    test('a failing dialog counts as no', () async {
      platform = FakeAndroidPlatform();
      controller = AndroidAutomationController(
        platform: platform,
        consent: (ControlRequest request) async => throw StateError('no ui'),
      );
      await controller.start();
      final Map<String, dynamic> result = await controller.call(
        'request_control',
        <String, dynamic>{'reason': 'x'},
      );
      expect(result['granted'], isFalse);
    });
  });

  test('session changes from the device reach listeners', () async {
    await make();
    int notified = 0;
    controller.addListener(() => notified++);
    platform.listener!.onSessionChanged(
      const AndroidSessionInfo(
        state: 'active',
        reason: 'x',
        actionsUsed: 3,
        actionsMax: 10,
      ),
    );
    expect(notified, 1);
    expect(controller.session.isLive, isTrue);
    expect(controller.session.actionsUsed, 3);
    await controller.stopSession();
    expect(platform.calls, contains('stopSession'));
  });

  test('session and status maps from the channel are parsed', () {
    final AndroidServiceStatus status = AndroidServiceStatus.fromMap(
      <Object?, Object?>{
        'supported': true,
        'enabled': true,
        'connected': false,
        'sdk_int': 34,
        'session': <Object?, Object?>{
          'state': 'paused',
          'reason': 'why',
          'expires_at_ms': 99,
          'actions_used': 2,
          'actions_max': 7,
          'end_reason': null,
        },
      },
    );
    expect(status.enabled, isTrue);
    expect(status.connected, isFalse);
    expect(status.sdkInt, 34);
    expect(status.session.state, 'paused');
    expect(status.session.isLive, isTrue);
    expect(status.session.actionsMax, 7);
    expect(AndroidServiceStatus.fromMap(null).supported, isFalse);
    expect(const AndroidSessionInfo(state: 'ended').isLive, isFalse);
  });
}
