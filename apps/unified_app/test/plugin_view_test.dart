import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/plugins/presentation/plugin_view.dart';

PluginEntry _plugin({
  bool valid = true,
  String? error,
  Map<String, String> views = const <String, String>{
    'context': 'context/index.html',
    'main': 'main/index.html',
  },
}) => PluginEntry(
  uuid: 'p1',
  pluginId: 'com.example.email',
  name: 'Email',
  sourceType: 'zip',
  views: views,
  valid: valid,
  error: error,
);

Future<void> _pump(WidgetTester tester, PluginView view) => tester.pumpWidget(
  MaterialApp(home: Scaffold(body: view)),
);

void main() {
  final Uri base = Uri.parse('http://127.0.0.1:51515/api/v1/');

  testWidgets('shows a message when the requested slot has no view', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      PluginView(
        plugin: _plugin(views: const <String, String>{'main': 'main.html'}),
        slot: PluginViewSlot.context,
        engineBaseUri: base,
        engineToken: 't',
      ),
    );
    expect(find.textContaining('no context view'), findsOneWidget);
  });

  testWidgets('shows the plugin error when it is invalid', (
    WidgetTester tester,
  ) async {
    await _pump(
      tester,
      PluginView(
        plugin: _plugin(valid: false, error: 'missing plugin.json'),
        slot: PluginViewSlot.main,
        engineBaseUri: base,
        engineToken: 't',
      ),
    );
    expect(find.textContaining('missing plugin.json'), findsOneWidget);
  });
}
