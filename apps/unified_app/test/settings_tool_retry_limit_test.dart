import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';

final class _FakeSocket implements EngineSocket {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'the tool retry limit is read and saved engine-wide (no client scope)',
    () async {
      final List<Object?> puts = <Object?>[];
      String stored =
          '[{"key":"tool_retry_limit","value":"5"},'
          '{"key":"tool_retry_limit","value":"9","client":"desktop"}]';
      final EngineRepository repository = EngineRepository(
        rest: RestEngineClient(
          baseUri: Uri.parse('http://127.0.0.1:50506/api/v1/'),
          token: 't',
          client: MockClient((http.Request request) async {
            if (request.method == 'PUT') {
              final Object? body = jsonDecode(request.body);
              puts.add(body);
              return http.Response(
                jsonEncode(body),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }
            final bool retryKey =
                request.url.queryParameters['key'] == 'tool_retry_limit';
            return http.Response(
              retryKey ? stored : '[]',
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }),
        ),
        socket: _FakeSocket(),
      );
      final DashboardSettingsController settings = DashboardSettingsController(
        repositoryProvider: () => repository,
      );
      addTearDown(settings.dispose);

      expect(
        settings.toolRetryLimit,
        DashboardSettingsController.defaultToolRetryLimit,
      );
      await settings.loadGeneralSettings(force: true);
      // Only the engine-wide row is the engine's setting.
      expect(settings.toolRetryLimit, 5);

      await settings.setToolRetryLimit(2);
      expect(settings.toolRetryLimit, 2);
      expect(puts.single, <Object?>[
        <String, Object?>{'key': 'tool_retry_limit', 'value': '2'},
      ]);

      await settings.setToolRetryLimit(99);
      expect(
        settings.toolRetryLimit,
        DashboardSettingsController.maxToolRetryLimit,
      );
      stored = '[]';
    },
  );
}
