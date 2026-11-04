import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

AgentGraph _graph(List<Map<String, dynamic>> nodes, {String entry = 'a'}) =>
    AgentGraph.fromJson(<String, dynamic>{
      'graph_id': 'agent.test',
      'entry_node': entry,
      'nodes': nodes,
    });

Map<String, dynamic> _node(
  String id,
  String type, [
  List<Map<String, dynamic>> transitions = const <Map<String, dynamic>>[],
]) => <String, dynamic>{'id': id, 'type': type, 'transitions': transitions};

Map<String, dynamic> _to(String target, [Map<String, dynamic>? when]) =>
    <String, dynamic>{'target': target, if (when != null) 'when': when};

void main() {
  group('AgentGraph parsing', () {
    test('reads the engine JSON, including prompts, tools and conditions', () {
      final AgentGraph graph = AgentGraph.fromJson(<String, dynamic>{
        'graph_id': 'agent.job',
        'entry_node': 'plan',
        'description': 'Apply for jobs',
        'max_steps': 12,
        'nodes': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'plan',
            'type': 'llm',
            'system_prompt': 'Plan it.',
            'tools': <String>['builtin:*'],
            'output_state': 'route',
            'stream': false,
            'transitions': <Map<String, dynamic>>[
              _to('act', <String, dynamic>{
                'path': 'route',
                'operator': 'equals',
                'value': 'apply',
              }),
              _to('done'),
            ],
          },
          _node('act', 'tool', <Map<String, dynamic>>[_to('done')]),
          _node('done', 'end'),
        ],
      });
      expect(graph.maxSteps, 12);
      expect(graph.description, 'Apply for jobs');
      final AgentGraphNode plan = graph.node('plan')!;
      expect(plan.prompt, 'Plan it.');
      expect(plan.tools, <String>['builtin:*']);
      expect(plan.stream, isFalse);
      expect(plan.transitions.first.condition!.label, 'route = apply');
      expect(plan.transitions.last.condition, isNull);
      expect(graph.node('done')!.isEnd, isTrue);
      expect(graph.node('missing'), isNull);
    });

    test('tolerates a graph with missing pieces instead of throwing', () {
      final AgentGraph graph = AgentGraph.fromJson(<String, dynamic>{});
      expect(graph.nodes, isEmpty);
      expect(AgentGraphLayout.of(graph).positions, isEmpty);
    });

    test('condition labels read naturally', () {
      expect(
        const AgentGraphCondition(path: 'x', operator: 'exists').label,
        'x exists',
      );
      expect(
        const AgentGraphCondition(path: 'x', operator: 'truthy').label,
        'x',
      );
      expect(
        const AgentGraphCondition(
          path: 'x',
          operator: 'not_equals',
          value: 'no',
        ).label,
        'x ≠ no',
      );
    });
  });

  group('AgentGraphLayout', () {
    test('a chain lays out left to right, one layer per step', () {
      final AgentGraphLayout layout = AgentGraphLayout.of(
        _graph(<Map<String, dynamic>>[
          _node('a', 'llm', <Map<String, dynamic>>[_to('b')]),
          _node('b', 'llm', <Map<String, dynamic>>[_to('c')]),
          _node('c', 'end'),
        ]),
        nodeWidth: 100,
        nodeHeight: 50,
        gapX: 20,
        gapY: 10,
      );
      expect(layout.positions['a']!.x, 0);
      expect(layout.positions['b']!.x, 120);
      expect(layout.positions['c']!.x, 240);
      expect(layout.width, 340);
      expect(layout.edges.map((AgentGraphEdgeLayout e) => e.isBack), <bool>[
        false,
        false,
      ]);
      // Forward arrows leave the right side and enter the left side.
      expect(layout.edges.first.from.x, 100);
      expect(layout.edges.first.to.x, 120);
    });

    test('branches share a layer and a node waits for its longest path', () {
      // a -> b -> d, a -> c -> d, a -> d: d is after both b and c.
      final AgentGraphLayout layout = AgentGraphLayout.of(
        _graph(<Map<String, dynamic>>[
          _node('a', 'condition', <Map<String, dynamic>>[
            _to('b', <String, dynamic>{'path': 'k', 'value': 1}),
            _to('c', <String, dynamic>{'path': 'k', 'value': 2}),
            _to('d'),
          ]),
          _node('b', 'llm', <Map<String, dynamic>>[_to('d')]),
          _node('c', 'llm', <Map<String, dynamic>>[_to('d')]),
          _node('d', 'end'),
        ]),
        nodeWidth: 100,
        nodeHeight: 50,
        gapX: 20,
        gapY: 10,
      );
      expect(layout.positions['b']!.x, layout.positions['c']!.x);
      expect(layout.positions['b']!.y, isNot(layout.positions['c']!.y));
      expect(layout.positions['d']!.x, 240);
      // The unconditional edge among conditional ones is the "otherwise".
      final AgentGraphEdgeLayout fallback = layout.edges.firstWhere(
        (AgentGraphEdgeLayout e) => e.fromId == 'a' && e.toId == 'd',
      );
      expect(fallback.isDefault, isTrue);
      expect(fallback.label, 'otherwise');
    });

    test('a loop does not push nodes right and its edge is marked as back', () {
      // work -> review -> (retry) work | done
      final AgentGraphLayout layout = AgentGraphLayout.of(
        _graph(<Map<String, dynamic>>[
          _node('work', 'llm', <Map<String, dynamic>>[_to('review')]),
          _node('review', 'llm', <Map<String, dynamic>>[
            _to('work', <String, dynamic>{
              'path': 'verdict',
              'value': 'retry',
            }),
            _to('done'),
          ]),
          _node('done', 'end'),
        ], entry: 'work'),
        nodeWidth: 100,
        nodeHeight: 50,
        gapX: 20,
        gapY: 10,
      );
      expect(layout.positions['work']!.x, 0);
      expect(layout.positions['review']!.x, 120);
      expect(layout.positions['done']!.x, 240);
      final AgentGraphEdgeLayout retry = layout.edges.firstWhere(
        (AgentGraphEdgeLayout e) => e.fromId == 'review' && e.toId == 'work',
      );
      expect(retry.isBack, isTrue);
      expect(retry.label, 'verdict = retry');
      // A loop runs top to top so it can arc over the diagram.
      expect(retry.from.y, layout.positions['review']!.y);
      expect(retry.to.y, layout.positions['work']!.y);
    });

    test('a self loop and an unreachable node do not break the layout', () {
      final AgentGraphLayout layout = AgentGraphLayout.of(
        _graph(<Map<String, dynamic>>[
          _node('a', 'llm', <Map<String, dynamic>>[_to('a'), _to('z')]),
          _node('z', 'end'),
          _node('orphan', 'end'),
        ]),
      );
      expect(layout.positions.keys, containsAll(<String>['a', 'z', 'orphan']));
      expect(layout.positions['orphan']!.x, 0);
      expect(
        layout.edges.where((AgentGraphEdgeLayout e) => e.isBack),
        hasLength(1),
      );
    });

    test('an edge to an unknown node is skipped', () {
      final AgentGraphLayout layout = AgentGraphLayout.of(
        _graph(<Map<String, dynamic>>[
          _node('a', 'llm', <Map<String, dynamic>>[_to('ghost')]),
        ]),
      );
      expect(layout.edges, isEmpty);
    });
  });

  group('AgentInfo.toRequest', () {
    const AgentInfo agent = AgentInfo(
      uuid: 'a1',
      name: 'Smith',
      description: 'd',
      instructions: 'i',
      graphConfig: '{"graph_id":"x"}',
      skillsConfig: '["Apply"]',
    );

    test('keeps the graph and skills, so saving the form cannot wipe them', () {
      final Map<String, dynamic> json = agent.toRequest().toJson();
      expect(json['graphConfig'], '{"graph_id":"x"}');
      expect(json['skillsConfig'], '["Apply"]');
      expect(json['name'], 'Smith');
      expect(agent.skills, <String>['Apply']);
    });

    test('can replace or clear each of them', () {
      expect(agent.toRequest(graphConfig: '{}').graphConfig, '{}');
      expect(agent.toRequest(clearGraph: true).graphConfig, isNull);
      expect(agent.toRequest(clearSkills: true).skillsConfig, isNull);
      expect(agent.hasGraph, isTrue);
    });

    test('reads graph fields from camel or snake case JSON', () {
      expect(
        AgentInfo.fromJson(<String, dynamic>{
          'uuid': 'a',
          'graphConfig': 'g',
        }).graphConfig,
        'g',
      );
      expect(
        AgentInfo.fromJson(<String, dynamic>{
          'uuid': 'a',
          'skills_config': 's',
        }).skillsConfig,
        's',
      );
    });
  });

  group('graph REST calls', () {
    RestEngineClient client(http.Response Function(http.Request) respond) =>
        RestEngineClient(
          baseUri: Uri.parse('http://engine/api/v1/'),
          token: 't',
          client: MockClient((http.Request r) async => respond(r)),
        );

    http.Response json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );

    test('reads the effective graph, the template, and a check', () async {
      final List<String> seen = <String>[];
      final RestEngineClient rest = client((http.Request r) {
        seen.add('${r.method} ${r.url.path}');
        if (r.url.path.endsWith('/graph')) {
          return json(<String, dynamic>{
            'isCustom': true,
            'outline': 'o',
            'graph': <String, dynamic>{
              'graph_id': 'g',
              'entry_node': 'a',
              'nodes': <Map<String, dynamic>>[_node('a', 'end')],
            },
          });
        }
        if (r.url.path.endsWith('/template')) {
          return json(<String, dynamic>{
            'graph': <String, dynamic>{'graph_id': 'starter'},
          });
        }
        expect(jsonDecode(r.body), <String, dynamic>{'graph': '{"x":1}'});
        return json(<String, dynamic>{'ok': false, 'error': 'bad'});
      });
      final AgentGraphView view = await rest.getAgentGraph('a/1');
      expect(view.isCustom, isTrue);
      expect(view.graph.nodes.single.isEnd, isTrue);
      expect((await rest.getAgentGraphTemplate())['graph_id'], 'starter');
      final AgentGraphCheck check = await rest.validateAgentGraph('{"x":1}');
      expect(check.ok, isFalse);
      expect(check.error, 'bad');
      expect(seen, <String>[
        'GET /api/v1/agents/a%2F1/graph',
        'GET /api/v1/agent-graphs/template',
        'POST /api/v1/agent-graphs/validate',
      ]);
    });
  });
}
