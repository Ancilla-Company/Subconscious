import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/android_automation/android_automation_controller.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';

import 'fake_android_platform.dart';

final class _Result {
  const _Result(this.turnId, this.requestId, this.ok, this.result, this.error);
  final String turnId;
  final String requestId;
  final bool ok;
  final Object? result;
  final String? error;
}

final class _FakeSocket implements EngineSocket {
  final StreamController<WireFrame> controller =
      StreamController<WireFrame>.broadcast(sync: true);
  final List<List<ClientToolGroup>> registrations = <List<ClientToolGroup>>[];
  final List<_Result> results = <_Result>[];

  @override
  bool get isConnected => true;
  @override
  Stream<WireFrame> get frames => controller.stream;
  @override
  Future<void> connect() async {}
  @override
  void registerUiTools() {}
  @override
  void registerClientTools(List<ClientToolGroup> groups) =>
      registrations.add(groups);
  @override
  void sendClientToolResult({
    required String turnId,
    required String requestId,
    required bool ok,
    Object? result,
    String? error,
  }) => results.add(_Result(turnId, requestId, ok, result, error));
  @override
  Future<void> close() async {}
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeSocket socket;
  late FakeAndroidPlatform platform;
  late AndroidAutomationController automation;
  late DashboardController controller;

  Future<void> start(WidgetTester tester) async {
    platform = FakeAndroidPlatform();
    automation = AndroidAutomationController(
      platform: platform,
      consent: (ControlRequest request) async => true,
    );
    await automation.start();
    controller = DashboardController(
      ({Uri? explicitEndpoint, String? explicitToken}) async =>
          EngineRepository(
            rest: RestEngineClient(
              baseUri: Uri.parse('http://127.0.0.1:51516/api/v1/'),
              token: 't',
              client: MockClient(
                (http.Request r) async => r.url.path.endsWith('/health')
                    ? _json(<String, dynamic>{'status': 'ok'})
                    : _json(<dynamic>[]),
              ),
            ),
            socket: socket,
          ),
    );
    controller.localTools.add(automation);
    unawaited(controller.load());
    await _settle(tester);
  }

  setUp(() => socket = _FakeSocket());

  testWidgets('the android group is registered when the engine connects', (
    WidgetTester tester,
  ) async {
    await start(tester);
    expect(controller.isConnected, isTrue, reason: '${controller.error}');
    expect(socket.registrations, hasLength(1));
    final ClientToolGroup group = socket.registrations.single.single;
    expect(group.group, 'android');
    expect(group.tools.map((ClientToolDefinition t) => t.id), contains('tap'));
    controller.dispose();
    await tester.pump();
  });

  testWidgets('turning the service off sends an empty group, on sends it again', (
    WidgetTester tester,
  ) async {
    await start(tester);
    platform.setService(enabled: false, connected: false);
    expect(socket.registrations.last.single.group, 'android');
    expect(socket.registrations.last.single.tools, isEmpty);
    platform.setService(enabled: true, connected: true);
    expect(socket.registrations.last.single.tools, isNotEmpty);
    controller.dispose();
    await tester.pump();
  });

  testWidgets('client.tool.request for android runs on the device and returns media', (
    WidgetTester tester,
  ) async {
    await start(tester);
    platform.results['screenshot'] = <String, dynamic>{
      'ok': true,
      'media': <dynamic>[
        <String, dynamic>{
          'kind': 'image',
          'mime': 'image/jpeg',
          'width': 1,
          'height': 1,
          'data': 'AA==',
        },
      ],
    };
    socket.controller.add(
      const WireFrame(
        type: 'client.tool.request',
        id: 'turn-1',
        data: <String, dynamic>{
          'request_id': 'r1',
          'tool_name': 'screenshot',
          'group': 'android',
          'arguments': <String, dynamic>{'max_edge': 800},
        },
      ),
    );
    await _settle(tester);
    expect(platform.executed.single.$1, 'screenshot');
    expect(platform.executed.single.$2, <String, dynamic>{'max_edge': 800});
    final _Result result = socket.results.single;
    expect(result.turnId, 'turn-1');
    expect(result.requestId, 'r1');
    expect(result.ok, isTrue);
    final Map<String, dynamic> body = result.result! as Map<String, dynamic>;
    expect(((body['media'] as List<dynamic>).single as Map)['mime'], 'image/jpeg');
    controller.dispose();
    await tester.pump();
  });

  testWidgets('a request while the service is off is failed', (
    WidgetTester tester,
  ) async {
    await start(tester);
    platform.setService(enabled: false, connected: false);
    socket.controller.add(
      const WireFrame(
        type: 'client.tool.request',
        id: 'turn-1',
        data: <String, dynamic>{
          'request_id': 'r2',
          'tool_name': 'tap',
          'group': 'android',
          'arguments': <String, dynamic>{'x': 1, 'y': 1},
        },
      ),
    );
    await _settle(tester);
    expect(platform.executed, isEmpty);
    expect(socket.results.single.ok, isFalse);
    controller.dispose();
    await tester.pump();
  });
}
