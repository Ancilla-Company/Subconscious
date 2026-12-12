import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';

final class _FakeSocket implements EngineSocket {
  final StreamController<WireFrame> controller =
      StreamController<WireFrame>.broadcast(sync: true);

  @override
  bool get isConnected => true;

  @override
  Stream<WireFrame> get frames => controller.stream;

  @override
  Future<void> connect() async {}

  @override
  void registerUiTools() {}

  @override
  Future<void> close() async {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

  test('a ui.language.changed frame tells the app to fetch the language again', () async {
    final _FakeSocket socket = _FakeSocket();
    final DashboardController controller = DashboardController(
      ({Uri? explicitEndpoint, String? explicitToken}) async => EngineRepository(
        rest: RestEngineClient(
          baseUri: Uri.parse('http://127.0.0.1:50506/api/v1/'),
          token: 't',
          client: MockClient(
            (http.Request request) async => http.Response(
              request.url.path.endsWith('/health')
                  ? jsonEncode(<String, String>{'status': 'ok'})
                  : '[]',
              200,
              headers: <String, String>{'content-type': 'application/json'},
            ),
          ),
        ),
        socket: socket,
      ),
    );
    await controller.load();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    addTearDown(controller.dispose);

    int calls = 0;
    controller.onLanguageChanged = () => calls++;
    socket.controller.add(
      const WireFrame(
        type: 'ui.language.changed',
        data: <String, dynamic>{'setting': 'fr', 'effective': 'fr'},
      ),
    );
    expect(calls, 1);
  });
}
