import 'dart:convert';
import 'dart:io';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/android_automation/android_tool_definitions.dart';

/// The tools of contracts.md section 3: id -> (operation, required fields).
const Map<String, (String, List<String>)> _contract =
    <String, (String, List<String>)>{
      'request_control': ('execute', <String>['reason']),
      'capabilities': ('read', <String>[]),
      'get_screen': ('read', <String>[]),
      'screenshot': ('read', <String>[]),
      'tap': ('execute', <String>[]),
      'long_press': ('execute', <String>[]),
      'swipe': ('execute', <String>['x1', 'y1', 'x2', 'y2']),
      'scroll': ('execute', <String>['direction']),
      'type': ('execute', <String>['text']),
      'key': ('execute', <String>['key']),
      'launch_app': ('execute', <String>[]),
      'wait': ('execute', <String>[]),
    };

Map<String, dynamic> _properties(ClientToolDefinition tool) =>
    (tool.inputSchema['properties']! as Map<String, dynamic>);

ClientToolDefinition _tool(String id) => AndroidToolDefinitions.tools
    .firstWhere((ClientToolDefinition tool) => tool.id == id);

void main() {
  test('the group is named android and lists exactly the contract tools', () {
    expect(AndroidToolDefinitions.all.group, 'android');
    expect(AndroidToolDefinitions.all.title, 'Android device');
    expect(
      AndroidToolDefinitions.tools.map((ClientToolDefinition t) => t.id),
      _contract.keys.toList(),
    );
  });

  test('operations and required fields match the contract', () {
    for (final ClientToolDefinition tool in AndroidToolDefinitions.tools) {
      final (String operation, List<String> required) = _contract[tool.id]!;
      expect(tool.operation, operation, reason: tool.id);
      expect(
        (tool.inputSchema['required'] as List<dynamic>?) ?? const <dynamic>[],
        required,
        reason: tool.id,
      );
      expect(tool.inputSchema['type'], 'object', reason: tool.id);
      for (final String field in required) {
        expect(_properties(tool), contains(field), reason: '${tool.id}.$field');
      }
      expect(tool.description, isNotEmpty, reason: tool.id);
      expect(tool.readOnly, operation == 'read', reason: tool.id);
    }
  });

  test('timeouts: 30 seconds for actions, 60 for request_control', () {
    for (final ClientToolDefinition tool in AndroidToolDefinitions.tools) {
      expect(
        tool.timeoutSeconds,
        tool.id == 'request_control' ? 60 : 30,
        reason: tool.id,
      );
    }
    expect(AndroidToolDefinitions.consentTimeoutSeconds, lessThan(60));
  });

  test('request_control: reason, minutes 1..60 (15), max_actions 1..1000 (200)',
      () {
    final Map<String, dynamic> props = _properties(_tool('request_control'));
    expect(props['reason']['type'], 'string');
    expect(props['minutes'], containsPair('minimum', 1));
    expect(props['minutes'], containsPair('maximum', 60));
    expect(props['minutes'], containsPair('default', 15));
    expect(props['max_actions'], containsPair('minimum', 1));
    expect(props['max_actions'], containsPair('maximum', 1000));
    expect(props['max_actions'], containsPair('default', 200));
  });

  test('get_screen and screenshot parameters and defaults', () {
    final Map<String, dynamic> screen = _properties(_tool('get_screen'));
    expect(screen['max_nodes'], containsPair('default', 400));
    expect(screen['include_offscreen'], containsPair('default', false));
    final Map<String, dynamic> shot = _properties(_tool('screenshot'));
    expect(shot['target']['enum'], <String>['display', 'window']);
    expect(shot['target'], containsPair('default', 'display'));
    expect(shot['window_id']['type'], 'integer');
    expect(shot['max_edge'], containsPair('default', 1568));
  });

  test('action tools: targets, durations, observe', () {
    for (final String id in <String>['tap', 'long_press']) {
      final Map<String, dynamic> props = _properties(_tool(id));
      expect(props.keys, containsAll(<String>['ref', 'x', 'y', 'observe']));
    }
    expect(
      _properties(_tool('long_press'))['duration_ms'],
      containsPair('default', 600),
    );
    expect(
      _properties(_tool('swipe'))['duration_ms'],
      containsPair('default', 300),
    );
    expect(_properties(_tool('scroll'))['direction']['enum'], <String>[
      'up',
      'down',
      'left',
      'right',
    ]);
    expect(_properties(_tool('scroll')).keys, contains('ref'));
    final Map<String, dynamic> type = _properties(_tool('type'));
    expect(type.keys, containsAll(<String>['text', 'ref', 'replace', 'submit']));
    expect(type['replace'], containsPair('default', true));
    expect(type['submit'], containsPair('default', false));
    expect(_properties(_tool('key'))['key']['enum'], <String>[
      'back',
      'home',
      'recents',
      'notifications',
      'quick_settings',
      'power_dialog',
      'lock_screen',
    ]);
    expect(_properties(_tool('launch_app')).keys, containsAll(<String>[
      'package',
      'name',
    ]));
    final Map<String, dynamic> wait = _properties(_tool('wait'));
    expect(wait['ms'], containsPair('minimum', 0));
    expect(wait['ms'], containsPair('maximum', 10000));
    expect(wait['ms'], containsPair('default', 500));
    expect(wait.keys, contains('until_text'));
  });

  test('every action tool takes observe: none|tree|screenshot|both', () {
    for (final String id in <String>[
      'tap',
      'long_press',
      'swipe',
      'scroll',
      'type',
      'key',
      'launch_app',
      'wait',
    ]) {
      final Map<String, dynamic> observe =
          _properties(_tool(id))['observe'] as Map<String, dynamic>;
      expect(observe['enum'], <String>['none', 'tree', 'screenshot', 'both']);
      expect(observe['default'], 'tree');
    }
  });

  test('the registration frame is plain JSON with the wire field names', () {
    final Map<String, dynamic> data = AndroidToolDefinitions.all
        .toRegisterData();
    final Map<String, dynamic> decoded =
        jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
    expect(decoded['group'], 'android');
    final List<dynamic> tools = decoded['tools'] as List<dynamic>;
    expect(tools, hasLength(_contract.length));
    for (final Map<String, dynamic> tool in tools.cast<Map<String, dynamic>>()) {
      expect(
        tool.keys,
        containsAll(<String>[
          'id',
          'description',
          'input_schema',
          'operation',
          'timeout_seconds',
        ]),
      );
    }
    // The empty group is how the engine is told the service is off.
    expect(AndroidToolDefinitions.none.toRegisterData()['tools'], isEmpty);
    expect(AndroidToolDefinitions.none.group, 'android');
  });

  test('tool ids match the table in contracts.md', () {
    final File contract = File(
      '../../.agents/tasks/desktop-automation/contracts.md',
    );
    if (!contract.existsSync()) {
      markTestSkipped('contracts.md is not next to this package.');
      return;
    }
    final List<String> lines = contract.readAsLinesSync();
    final int start = lines.indexWhere(
      (String line) => line.startsWith('| id | operation | input |'),
    );
    expect(start, greaterThanOrEqualTo(0));
    final Map<String, String> rows = <String, String>{};
    for (final String line in lines.skip(start + 2)) {
      if (!line.startsWith('|')) break;
      final List<String> cells = line.split('|').map((String c) => c.trim()).toList();
      rows[cells[1].replaceAll('`', '')] = cells[2];
    }
    expect(rows.keys.toList(), _contract.keys.toList());
    for (final MapEntry<String, String> row in rows.entries) {
      expect(row.value, _contract[row.key]!.$1, reason: row.key);
    }
  });
}
