import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/agents/presentation/agent_workflow_section.dart';
import 'screen_helpers.dart';

/// A router-style graph with a retry loop, as the engine would send it.
const Map<String, dynamic> _graph = <String, dynamic>{
  'graph_id': 'agent.job',
  'entry_node': 'plan',
  'description': 'Plan, do, review',
  'max_steps': 20,
  'nodes': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'plan',
      'type': 'llm',
      'system_prompt': 'Plan the job carefully.',
      'tools': <String>['builtin:*'],
      'output_state': 'plan',
      'stream': false,
      'transitions': <Map<String, dynamic>>[
        <String, dynamic>{'target': 'review'},
      ],
    },
    <String, dynamic>{
      'id': 'review',
      'type': 'llm',
      'system_prompt': 'Review it.',
      'stream': true,
      'transitions': <Map<String, dynamic>>[
        <String, dynamic>{
          'target': 'plan',
          'when': <String, dynamic>{
            'path': 'plan',
            'operator': 'equals',
            'value': 'retry',
          },
        },
        <String, dynamic>{'target': 'done'},
      ],
    },
    <String, dynamic>{'id': 'done', 'type': 'end', 'transitions': <Object>[]},
  ],
};

class _Engine {
  _Engine({this.custom = true});

  bool custom;
  final List<String> calls = <String>[];
  Map<String, dynamic>? validated;

  RestEngineClient get rest => RestEngineClient(
    baseUri: Uri.parse('http://engine/api/v1/'),
    token: 't',
    client: MockClient((http.Request request) async {
      calls.add('${request.method} ${request.url.path}');
      Map<String, dynamic> body;
      if (request.url.path.endsWith('/graph')) {
        body = <String, dynamic>{
          'isCustom': custom,
          'graph': _graph,
          'outline': 'o',
        };
      } else if (request.url.path.endsWith('/template')) {
        body = <String, dynamic>{
          'graph': <String, dynamic>{'graph_id': 'starter'},
        };
      } else if (request.url.path.endsWith('/validate')) {
        final Map<String, dynamic> sent =
            jsonDecode(request.body) as Map<String, dynamic>;
        validated = jsonDecode(sent['graph'] as String) as Map<String, dynamic>;
        body = validated!.containsKey('entry_node')
            ? <String, dynamic>{
                'ok': true,
                'outline': 'fine',
                'graph': validated,
              }
            : <String, dynamic>{'ok': false, 'error': 'entry_node is missing'};
      } else {
        body = <String, dynamic>{
          'skills': <Object>[],
        };
      }
      return http.Response(
        jsonEncode(
          request.url.path.endsWith('/skills') ? <Object>[] : body,
        ),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }),
  );
}

Widget _app(Widget child) =>
    MaterialApp(home: Scaffold(body: AppFormTheme(child: SingleChildScrollView(child: child))));

void main() {
  const AgentInfo agent = AgentInfo(
    uuid: 'a1',
    name: 'Smith',
    graphConfig: '{"graph_id":"agent.job"}',
  );

  group('AgentWorkflowSection', () {
    testWidgets('draws the steps, marks the start and the custom workflow', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(900, 1400));
      final _Engine engine = _Engine();
      await tester.pumpWidget(
        _app(
          AgentWorkflowSection(
            rest: () => engine.rest,
            saveAgent: (AgentInfo a, AgentRequest r) async => a,
            agent: agent,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppWhiteboard), findsOneWidget);
      expect(find.text('Custom workflow'), findsOneWidget);
      expect(find.text('3 steps'), findsOneWidget);
      expect(find.text('Plan, do, review'), findsOneWidget);
      for (final String id in <String>['plan', 'review', 'done']) {
        expect(find.text(id), findsOneWidget);
      }
      expect(find.text('START'), findsOneWidget);
      // A summary of what each step does, on its card.
      expect(find.text('Plan the job carefully.'), findsOneWidget);
      expect(find.text('Edit workflow'), findsOneWidget);
      expect(find.text('Use default'), findsOneWidget);
    });

    testWidgets('selecting a step shows its prompt, tools and next steps', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(900, 1400));
      final _Engine engine = _Engine();
      await tester.pumpWidget(
        _app(
          AgentWorkflowSection(
            rest: () => engine.rest,
            saveAgent: (AgentInfo a, AgentRequest r) async => a,
            agent: agent,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Prompt'), findsNothing);

      await tester.tap(find.text('review'));
      await tester.pumpAndSettle();
      expect(find.text('Prompt'), findsOneWidget);
      // The loop back to plan, with its condition, and the fallback to done.
      expect(find.text('→ plan  when plan = retry'), findsOneWidget);
      expect(find.text('→ done  (otherwise)'), findsOneWidget);

      // Tapping it again closes the panel.
      await tester.tap(find.text('review'));
      await tester.pumpAndSettle();
      expect(find.text('Prompt'), findsNothing);
    });

    testWidgets('an agent with no workflow shows the default and offers to customise', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(900, 1400));
      final _Engine engine = _Engine(custom: false);
      await tester.pumpWidget(
        _app(
          AgentWorkflowSection(
            rest: () => engine.rest,
            saveAgent: (AgentInfo a, AgentRequest r) async => a,
            agent: const AgentInfo(uuid: 'a1', name: 'Smith'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Default workflow'), findsOneWidget);
      expect(find.text('Customise workflow'), findsOneWidget);
      expect(find.text('Use default'), findsNothing);
    });

    testWidgets('Check reports the engine verdict, Save sends the checked graph', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(1000, 1600));
      final _Engine engine = _Engine();
      AgentRequest? saved;
      await tester.pumpWidget(
        _app(
          AgentWorkflowSection(
            rest: () => engine.rest,
            saveAgent: (AgentInfo a, AgentRequest r) async {
              saved = r;
              return a;
            },
            agent: agent,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit workflow'));
      await tester.pumpAndSettle();
      expect(find.text('Edit workflow'), findsWidgets);
      expect(find.text('Start from template'), findsOneWidget);

      // A broken graph is reported and not saved.
      await tester.enterText(find.byType(TextFormField), '{"graph_id":"x"}');
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(find.text('entry_node is missing'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved, isNull);
      expect(find.text('entry_node is missing'), findsOneWidget);

      // A good one saves, and the whole agent is sent so nothing else is cleared.
      await tester.enterText(
        find.byType(TextFormField),
        '{"graph_id":"x","entry_node":"a"}',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(jsonDecode(saved!.graphConfig!)['entry_node'], 'a');
      expect(saved!.name, 'Smith');
    });

    testWidgets('Use default clears only the workflow, after confirming', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(900, 1400));
      final _Engine engine = _Engine();
      AgentRequest? saved;
      const AgentInfo full = AgentInfo(
        uuid: 'a1',
        name: 'Smith',
        instructions: 'Be smith.',
        skillsConfig: '["Apply"]',
        graphConfig: '{"graph_id":"agent.job"}',
      );
      await tester.pumpWidget(
        _app(
          AgentWorkflowSection(
            rest: () => engine.rest,
            saveAgent: (AgentInfo a, AgentRequest r) async {
              saved = r;
              return a;
            },
            agent: full,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use default'));
      await tester.pumpAndSettle();
      expect(saved, isNull); // asked first
      await tester.tap(find.widgetWithText(FilledButton, 'Use default'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.graphConfig, isNull);
      expect(saved!.skillsConfig, '["Apply"]');
      expect(saved!.instructions, 'Be smith.');
    });
  });

  group('AgentSkillsSection', () {
    testWidgets('picking a skill saves the list and keeps the rest of the agent', (
      WidgetTester tester,
    ) async {
      useScreen(tester, const Size(900, 1400));
      final MockClient client = MockClient((http.Request request) async {
        return http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{
              'uuid': 's1',
              'name': 'Apply',
              'sourceType': 'text',
              'description': 'Apply for jobs',
              'enabled': true,
              'valid': true,
            },
            <String, dynamic>{
              'uuid': 's2',
              'name': 'Off',
              'sourceType': 'text',
              'enabled': false,
              'valid': true,
            },
          ]),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      AgentRequest? saved;
      await tester.pumpWidget(
        _app(
          AgentSkillsSection(
            rest: () => RestEngineClient(
              baseUri: Uri.parse('http://engine/api/v1/'),
              token: 't',
              client: client,
            ),
            saveAgent: (AgentInfo a, AgentRequest r) async {
              saved = r;
              return a;
            },
            agent: const AgentInfo(
              uuid: 'a1',
              name: 'Smith',
              graphConfig: '{"graph_id":"agent.job"}',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Inheriting: no list yet.
      expect(find.text('Apply for jobs'), findsNothing);

      await tester.tap(find.text('Choose skills for this agent'));
      await tester.pumpAndSettle();
      expect(find.text('Apply for jobs'), findsOneWidget);
      expect(find.text('Off'), findsNothing); // a disabled skill is not offered

      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.skillsConfig, '["Apply"]');
      // The workflow rides along unchanged.
      expect(saved!.graphConfig, '{"graph_id":"agent.job"}');
    });
  });
}
