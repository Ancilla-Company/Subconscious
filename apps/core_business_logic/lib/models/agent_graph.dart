import 'dart:math' show Point, max;

/// A step in an agent's workflow graph, as the engine sends it
/// (`GET /api/v1/agents/{uuid}/graph`). `type` is `llm`, `tool`, `condition`
/// or `end`.
final class AgentGraphNode {
  const AgentGraphNode({
    required this.id,
    required this.type,
    this.prompt,
    this.tools = const <String>[],
    this.tool,
    this.outputState,
    this.stream = true,
    this.transitions = const <AgentGraphTransition>[],
  });

  final String id;
  final String type;

  /// The system prompt of an `llm` node.
  final String? prompt;

  /// The tool references an `llm` node may use.
  final List<String> tools;

  /// The tool a `tool` node calls.
  final String? tool;

  /// The state key an `llm` node saves its text under.
  final String? outputState;

  /// Whether the node answers the user (and so gets the agent's instructions).
  final bool stream;
  final List<AgentGraphTransition> transitions;

  bool get isEnd => type == 'end';

  factory AgentGraphNode.fromJson(Map<String, dynamic> json) => AgentGraphNode(
    id: json['id'] as String? ?? '',
    type: json['type'] as String? ?? 'llm',
    prompt: json['system_prompt'] as String?,
    tools: <String>[
      for (final Object? item in (json['tools'] as List<Object?>? ?? const <Object?>[]))
        if (item is String) item,
    ],
    tool: json['tool'] as String?,
    outputState: json['output_state'] as String?,
    stream: json['stream'] as bool? ?? true,
    transitions: <AgentGraphTransition>[
      for (final Object? item
          in (json['transitions'] as List<Object?>? ?? const <Object?>[]))
        if (item is Map) AgentGraphTransition.fromJson(item.cast<String, dynamic>()),
    ],
  );
}

/// An edge: go to [target] when [condition] holds (always, when null).
final class AgentGraphTransition {
  const AgentGraphTransition({required this.target, this.condition});

  final String target;
  final AgentGraphCondition? condition;

  factory AgentGraphTransition.fromJson(Map<String, dynamic> json) {
    final Object? when = json['when'];
    return AgentGraphTransition(
      target: json['target'] as String? ?? '',
      condition: when is Map
          ? AgentGraphCondition.fromJson(when.cast<String, dynamic>())
          : null,
    );
  }
}

final class AgentGraphCondition {
  const AgentGraphCondition({
    required this.path,
    this.operator = 'equals',
    this.value,
  });

  final String path;
  final String operator;
  final Object? value;

  factory AgentGraphCondition.fromJson(Map<String, dynamic> json) =>
      AgentGraphCondition(
        path: json['path'] as String? ?? '',
        operator: json['operator'] as String? ?? 'equals',
        value: json['value'],
      );

  /// A short human reading, for an edge label: `route = coding`.
  String get label => switch (operator) {
    'exists' => '$path exists',
    'truthy' => path,
    'not_equals' => '$path ≠ $value',
    _ => '$path = $value',
  };
}

/// An agent's whole workflow: the nodes, where it starts, and how it may move.
final class AgentGraph {
  const AgentGraph({
    required this.graphId,
    required this.entryNode,
    required this.nodes,
    this.description = '',
    this.maxSteps = 50,
  });

  final String graphId;
  final String entryNode;
  final String description;
  final int maxSteps;
  final List<AgentGraphNode> nodes;

  AgentGraphNode? node(String id) {
    for (final AgentGraphNode node in nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  factory AgentGraph.fromJson(Map<String, dynamic> json) => AgentGraph(
    graphId: json['graph_id'] as String? ?? '',
    entryNode: json['entry_node'] as String? ?? '',
    description: json['description'] as String? ?? '',
    maxSteps: (json['max_steps'] as num?)?.toInt() ?? 50,
    nodes: <AgentGraphNode>[
      for (final Object? item in (json['nodes'] as List<Object?>? ?? const <Object?>[]))
        if (item is Map) AgentGraphNode.fromJson(item.cast<String, dynamic>()),
    ],
  );
}

/// What `GET /api/v1/agents/{uuid}/graph` returns: the graph the agent runs.
/// [isCustom] is false when it has none of its own and uses the engine default.
/// A stored graph that no longer validates comes back with [error] set and the
/// raw [graph] so it can be fixed.
final class AgentGraphView {
  const AgentGraphView({
    required this.isCustom,
    required this.graph,
    this.outline,
    this.error,
  });

  final bool isCustom;
  final AgentGraph graph;
  final String? outline;
  final String? error;

  factory AgentGraphView.fromJson(Map<String, dynamic> json) => AgentGraphView(
    isCustom: json['isCustom'] as bool? ?? false,
    graph: AgentGraph.fromJson(
      (json['graph'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{},
    ),
    outline: json['outline'] as String?,
    error: json['error'] as String?,
  );
}

/// The result of asking the engine to check a graph.
final class AgentGraphCheck {
  const AgentGraphCheck({required this.ok, this.error, this.outline, this.graph});

  final bool ok;
  final String? error;
  final String? outline;

  /// The graph in the engine's canonical form, when [ok].
  final Map<String, dynamic>? graph;

  factory AgentGraphCheck.fromJson(Map<String, dynamic> json) => AgentGraphCheck(
    ok: json['ok'] as bool? ?? false,
    error: json['error'] as String?,
    outline: json['outline'] as String?,
    graph: (json['graph'] as Map?)?.cast<String, dynamic>(),
  );
}

// --- layout -------------------------------------------------------------------------------------

/// One arrow of a laid-out graph, in canvas coordinates.
final class AgentGraphEdgeLayout {
  const AgentGraphEdgeLayout({
    required this.fromId,
    required this.toId,
    required this.from,
    required this.to,
    this.label,
    this.isBack = false,
    this.isDefault = false,
  });

  final String fromId;
  final String toId;
  final Point<double> from;
  final Point<double> to;
  final String? label;

  /// Goes back to a step at or before its own (a loop).
  final bool isBack;

  /// The fallback among several: taken when no other condition holds.
  final bool isDefault;
}

/// Where every node sits and where every arrow runs.
final class AgentGraphLayout {
  const AgentGraphLayout({
    required this.positions,
    required this.edges,
    required this.width,
    required this.height,
  });

  /// Top-left of each node, by id.
  final Map<String, Point<double>> positions;
  final List<AgentGraphEdgeLayout> edges;
  final double width;
  final double height;

  /// Lays [graph] out left to right in layers: a node sits one layer after the
  /// longest chain of steps that leads to it. Edges that go back (loops) do not
  /// count towards layers and are marked [AgentGraphEdgeLayout.isBack] so they
  /// can be drawn as arcs. A node nothing reaches (an invalid, hand-edited
  /// graph) is still placed, in the first layer.
  factory AgentGraphLayout.of(
    AgentGraph graph, {
    double nodeWidth = 220,
    double nodeHeight = 96,
    double gapX = 90,
    double gapY = 36,
  }) {
    final Map<String, AgentGraphNode> byId = <String, AgentGraphNode>{
      for (final AgentGraphNode node in graph.nodes) node.id: node,
    };

    // Depth-first from the entry: an edge to a node still on the stack closes a loop.
    final Set<String> back = <String>{}; // "from->index" keys of loop edges
    final Set<String> visiting = <String>{};
    final Set<String> done = <String>{};
    final List<String> finish = <String>[];
    void visit(String id) {
      final AgentGraphNode? node = byId[id];
      if (node == null || done.contains(id)) return;
      visiting.add(id);
      for (int i = 0; i < node.transitions.length; i++) {
        final String target = node.transitions[i].target;
        if (visiting.contains(target)) {
          back.add('$id->$i');
        } else {
          visit(target);
        }
      }
      visiting.remove(id);
      done.add(id);
      finish.add(id);
    }

    visit(graph.entryNode);

    // Reverse finishing order is a topological order of the loop-free graph.
    final Map<String, int> layer = <String, int>{
      for (final AgentGraphNode node in graph.nodes) node.id: 0,
    };
    for (final String id in finish.reversed) {
      final AgentGraphNode node = byId[id]!;
      for (int i = 0; i < node.transitions.length; i++) {
        if (back.contains('$id->$i')) continue;
        final String target = node.transitions[i].target;
        if (!byId.containsKey(target)) continue;
        layer[target] = max(layer[target]!, layer[id]! + 1);
      }
    }

    final Map<int, List<AgentGraphNode>> columns = <int, List<AgentGraphNode>>{};
    for (final AgentGraphNode node in graph.nodes) {
      columns.putIfAbsent(layer[node.id]!, () => <AgentGraphNode>[]).add(node);
    }
    final int tallest = columns.values.fold<int>(
      1,
      (int most, List<AgentGraphNode> column) => max(most, column.length),
    );
    final double stackHeight = tallest * nodeHeight + (tallest - 1) * gapY;

    final Map<String, Point<double>> positions = <String, Point<double>>{};
    for (final MapEntry<int, List<AgentGraphNode>> column in columns.entries) {
      final double height =
          column.value.length * nodeHeight + (column.value.length - 1) * gapY;
      final double top = (stackHeight - height) / 2;
      for (int row = 0; row < column.value.length; row++) {
        positions[column.value[row].id] = Point<double>(
          column.key * (nodeWidth + gapX),
          top + row * (nodeHeight + gapY),
        );
      }
    }

    final List<AgentGraphEdgeLayout> edges = <AgentGraphEdgeLayout>[];
    for (final AgentGraphNode node in graph.nodes) {
      final Point<double>? from = positions[node.id];
      if (from == null) continue;
      final bool hasConditions = node.transitions.any(
        (AgentGraphTransition t) => t.condition != null,
      );
      for (int i = 0; i < node.transitions.length; i++) {
        final AgentGraphTransition transition = node.transitions[i];
        final Point<double>? to = positions[transition.target];
        if (to == null) continue;
        final bool isBack =
            back.contains('${node.id}->$i') || to.x <= from.x;
        final bool isDefault = hasConditions && transition.condition == null;
        // Forward arrows leave the right side and enter the left; loops run
        // top to top so they can arc over the diagram.
        final Point<double> start = isBack
            ? Point<double>(from.x + nodeWidth / 2, from.y)
            : Point<double>(from.x + nodeWidth, from.y + nodeHeight / 2);
        final Point<double> end = isBack
            ? Point<double>(to.x + nodeWidth / 2, to.y)
            : Point<double>(to.x, to.y + nodeHeight / 2);
        edges.add(
          AgentGraphEdgeLayout(
            fromId: node.id,
            toId: transition.target,
            from: start,
            to: end,
            label: transition.condition?.label ?? (isDefault ? 'otherwise' : null),
            isBack: isBack,
            isDefault: isDefault,
          ),
        );
      }
    }

    final int columnCount = columns.isEmpty ? 1 : columns.keys.reduce(max) + 1;
    return AgentGraphLayout(
      positions: positions,
      edges: edges,
      width: columnCount * nodeWidth + (columnCount - 1) * gapX,
      height: stackHeight,
    );
  }
}
