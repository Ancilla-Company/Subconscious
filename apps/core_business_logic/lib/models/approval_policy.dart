import 'dart:convert';

/// What happens when the model calls a tool.
enum ToolPolicy {
  /// The model never sees the tool.
  off('off', 'Off'),

  /// The user decides each call.
  ask('ask', 'Ask'),

  /// The tool runs without asking.
  allow('allow', 'Allow');

  const ToolPolicy(this.wire, this.label);

  final String wire;
  final String label;

  /// Reads a stored value the way the engine does: a boolean is the old format
  /// (true asks, false allows), and anything not understood asks, the safe
  /// side.
  static ToolPolicy fromJson(Object? value) {
    if (value is bool) return value ? ToolPolicy.ask : ToolPolicy.allow;
    if (value is String) {
      final String name = value.trim().toLowerCase();
      for (final ToolPolicy policy in ToolPolicy.values) {
        if (policy.wire == name) return policy;
      }
    }
    return ToolPolicy.ask;
  }
}

/// The kinds of thing a tool does. The engine classifies every tool as one.
enum ToolOperation {
  create('create', 'Create'),
  read('read', 'Read'),
  update('update', 'Update'),
  delete('delete', 'Delete');

  const ToolOperation(this.wire, this.label);

  final String wire;
  final String label;
}

/// A workspace's, agent's or thread's tool policy: one [ToolPolicy] per
/// operation, plus the tools the user remembered with "Always allow".
///
/// It reads every shape the engine reads (booleans, strings, the older
/// `query` and `mutation` keys) and writes the older boolean form while no
/// operation is Off, so an older app can still read what this one saves.
final class ApprovalPolicy {
  const ApprovalPolicy({
    this.create = ToolPolicy.ask,
    this.read = ToolPolicy.ask,
    this.update = ToolPolicy.ask,
    this.delete = ToolPolicy.ask,
    this.tools = const <String, ToolPolicy>{},
    this.extra = const <String, Object?>{},
  });

  final ToolPolicy create;
  final ToolPolicy read;
  final ToolPolicy update;
  final ToolPolicy delete;

  /// Per-tool policies by exact tool name.
  final Map<String, ToolPolicy> tools;

  /// Keys this version does not know, kept so saving never drops them.
  final Map<String, Object?> extra;

  static const Set<String> _known = <String>{
    'create',
    'read',
    'update',
    'delete',
    'query',
    'mutation',
    'tools',
  };

  ToolPolicy of(ToolOperation operation) => switch (operation) {
    ToolOperation.create => create,
    ToolOperation.read => read,
    ToolOperation.update => update,
    ToolOperation.delete => delete,
  };

  ApprovalPolicy withOperation(ToolOperation operation, ToolPolicy policy) =>
      ApprovalPolicy(
        create: operation == ToolOperation.create ? policy : create,
        read: operation == ToolOperation.read ? policy : read,
        update: operation == ToolOperation.update ? policy : update,
        delete: operation == ToolOperation.delete ? policy : delete,
        tools: tools,
        extra: extra,
      );

  /// The same policy without a per-tool entry, so the tool follows its
  /// operation again.
  ApprovalPolicy withoutTool(String tool) => ApprovalPolicy(
    create: create,
    read: read,
    update: update,
    delete: delete,
    tools: <String, ToolPolicy>{
      for (final MapEntry<String, ToolPolicy> entry in tools.entries)
        if (entry.key != tool) entry.key: entry.value,
    },
    extra: extra,
  );

  /// The tools the user chose to always allow, by name.
  List<String> get remembered => <String>[
    for (final MapEntry<String, ToolPolicy> entry in tools.entries)
      if (entry.value == ToolPolicy.allow) entry.key,
  ]..sort();

  /// Parses a stored value: a JSON string, a decoded map, or null. Anything
  /// unreadable gives the default (every operation asks).
  factory ApprovalPolicy.parse(Object? raw) {
    Object? value = raw;
    if (value is String) {
      if (value.trim().isEmpty) return const ApprovalPolicy();
      try {
        value = jsonDecode(value);
      } on FormatException {
        return const ApprovalPolicy();
      }
    }
    if (value is! Map) return const ApprovalPolicy();
    final Map<String, Object?> map = <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': entry.value,
    };
    // Older configs: `query` is read, `mutation` is create, update and delete.
    // An explicit key wins over them.
    ToolPolicy pick(String key, [String? legacy]) {
      if (map.containsKey(key)) return ToolPolicy.fromJson(map[key]);
      if (legacy != null && map.containsKey(legacy)) {
        return ToolPolicy.fromJson(map[legacy]);
      }
      return ToolPolicy.ask;
    }

    final Object? listed = map['tools'];
    return ApprovalPolicy(
      create: pick('create', 'mutation'),
      read: pick('read', 'query'),
      update: pick('update', 'mutation'),
      delete: pick('delete', 'mutation'),
      tools: <String, ToolPolicy>{
        if (listed is Map)
          for (final MapEntry<Object?, Object?> entry in listed.entries)
            if ('${entry.key}'.isNotEmpty)
              '${entry.key}': ToolPolicy.fromJson(entry.value),
      },
      extra: <String, Object?>{
        for (final MapEntry<String, Object?> entry in map.entries)
          if (!_known.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  /// The stored form. Booleans while no operation is Off, strings otherwise.
  Map<String, Object?> toJson() {
    final Map<ToolOperation, ToolPolicy> operations =
        <ToolOperation, ToolPolicy>{
          for (final ToolOperation operation in ToolOperation.values)
            operation: of(operation),
        };
    final bool legacy = !operations.values.contains(ToolPolicy.off);
    return <String, Object?>{
      ...extra,
      for (final MapEntry<ToolOperation, ToolPolicy> entry
          in operations.entries)
        entry.key.wire: legacy
            ? entry.value == ToolPolicy.ask
            : entry.value.wire,
      if (tools.isNotEmpty)
        'tools': <String, String>{
          for (final MapEntry<String, ToolPolicy> entry in tools.entries)
            entry.key: entry.value.wire,
        },
    };
  }

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is ApprovalPolicy &&
      other.create == create &&
      other.read == read &&
      other.update == update &&
      other.delete == delete &&
      _sameMap(other.tools, tools) &&
      jsonEncode(other.extra) == jsonEncode(extra);

  @override
  int get hashCode => Object.hash(create, read, update, delete, tools.length);

  static bool _sameMap(Map<String, ToolPolicy> a, Map<String, ToolPolicy> b) =>
      a.length == b.length &&
      a.entries.every(
        (MapEntry<String, ToolPolicy> entry) => b[entry.key] == entry.value,
      );
}

/// A tool the user chose to "Always allow" in a workspace.
final class RememberedPermission {
  const RememberedPermission({
    required this.tool,
    required this.operation,
    this.policy = ToolPolicy.allow,
  });

  final String tool;
  final String operation;
  final ToolPolicy policy;

  factory RememberedPermission.fromJson(Map<String, dynamic> json) =>
      RememberedPermission(
        tool: json['tool'] as String,
        operation: (json['operation'] as String?) ?? 'update',
        policy: ToolPolicy.fromJson(json['policy']),
      );
}
