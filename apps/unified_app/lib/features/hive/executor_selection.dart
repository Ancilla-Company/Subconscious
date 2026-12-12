import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One engine a task can run on (webrtc.md 7.4).
///
/// Connected clients (the browser extension, the phone, ...) are not options: an
/// agent reaches them on its own through the tools they register, see
/// [ConnectedClient].
@immutable
final class ExecutorOption {
  const ExecutorOption({
    required this.name,
    this.nodeId,
    this.platform,
    this.tier,
  });

  /// Hive node id; null means the engine this app is connected to (default).
  final String? nodeId;
  final String name;
  final String? platform;

  /// Connection tier of an open link (`direct`, `ws-relay`, ...), if any.
  final String? tier;

  bool get isHome => nodeId == null;

  /// A stable id for this option in the picker: the engine node, or the empty
  /// string for home.
  String get selectionKey => nodeId ?? '';

  String get subtitle => <String>[
    if (platform != null && platform!.isNotEmpty) platform!,
    if (tier != null && tier!.isNotEmpty) tier!,
  ].join(' \u00b7 ');

  @override
  bool operator ==(Object other) =>
      other is ExecutorOption &&
      other.nodeId == nodeId &&
      other.name == name &&
      other.platform == platform &&
      other.tier == tier;

  @override
  int get hashCode => Object.hash(nodeId, name, platform, tier);
}

/// One group of tools a connected client offers the agent (for example the
/// browser extension's `browser` group).
@immutable
final class ClientToolSummary {
  const ClientToolSummary({
    required this.group,
    required this.title,
    required this.count,
  });

  final String group;
  final String title;
  final int count;

  static ClientToolSummary? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final Object? group = raw['group'];
    if (group is! String || group.isEmpty) return null;
    final Object? title = raw['title'];
    final Object? count = raw['count'];
    return ClientToolSummary(
      group: group,
      title: title is String && title.isNotEmpty ? title : group,
      count: count is num ? count.toInt() : 0,
    );
  }
}

/// A client connected to the engine this app talks to. When it has registered
/// tools, the agent can act through it on its own (open a page in the browser,
/// run a command, tap on the phone); nobody has to pick it.
@immutable
final class ConnectedClient {
  const ConnectedClient({
    required this.id,
    required this.name,
    this.type,
    this.tools = const <ClientToolSummary>[],
  });

  final String id;
  final String name;

  /// Client type (`browser_extension`, `desktop`, ...), for the subtitle.
  final String? type;

  /// The tool groups this client has registered with the engine.
  final List<ClientToolSummary> tools;

  /// True when the agent can act through this client right now.
  bool get canAct => tools.any((ClientToolSummary t) => t.count > 0);

  /// What the agent can do here, e.g. `Browser (17 tools)`.
  String get toolsLabel => tools
      .where((ClientToolSummary t) => t.count > 0)
      .map(
        (ClientToolSummary t) =>
            '${t.title} (${t.count} ${t.count == 1 ? 'tool' : 'tools'})',
      )
      .join(', ');

  static ConnectedClient? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final Object? name = raw['name'];
    final Object? type = raw['type'];
    final Object? tools = raw['tools'];
    return ConnectedClient(
      id: id,
      name: name is String && name.isNotEmpty ? name : id,
      type: type is String && type.isNotEmpty ? type : null,
      tools: <ClientToolSummary>[
        if (tools is List)
          for (final Object? entry in tools)
            if (ClientToolSummary.tryParse(entry)
                case final ClientToolSummary summary)
              summary,
      ],
    );
  }
}

/// Source of executor choices for the composer and the devices page.
abstract interface class ExecutorDirectory implements Listenable {
  /// Home engine first, then other active online full nodes.
  List<ExecutorOption> get options;

  /// Connected clients the agent can act through (they have registered tools).
  List<ConnectedClient> get actingClients;

  /// Display name for [nodeId] (a node of the hive), or null when unknown.
  String? nameOf(String nodeId);

  /// Replaces the connected clients (from a live `clients.changed` engine
  /// frame), so the composer button updates at once.
  void applyConnectedClients(List<ConnectedClient> clients);

  Future<String?> loadSelection(String threadUuid);
  Future<void> saveSelection(String threadUuid, String? nodeId);
}
/// Per thread executor choice kept on this device only (never synced).
abstract interface class ExecutorPreferenceStore {
  Future<String?> read(String threadUuid);

  /// A null [nodeId] clears the choice (back to the home engine).
  Future<void> write(String threadUuid, String? nodeId);
}

final class MemoryExecutorPreferenceStore implements ExecutorPreferenceStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String threadUuid) async => _values[threadUuid];

  @override
  Future<void> write(String threadUuid, String? nodeId) async {
    if (nodeId == null) {
      _values.remove(threadUuid);
    } else {
      _values[threadUuid] = nodeId;
    }
  }
}

final class SecureExecutorPreferenceStore implements ExecutorPreferenceStore {
  SecureExecutorPreferenceStore(this._storage);
  final FlutterSecureStorage _storage;

  static String _key(String threadUuid) =>
      'subconscious.hive.executor.v1.$threadUuid';

  @override
  Future<String?> read(String threadUuid) async {
    try {
      final String? value = await _storage.read(key: _key(threadUuid));
      return value == null || value.isEmpty ? null : value;
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String threadUuid, String? nodeId) async {
    try {
      if (nodeId == null) {
        await _storage.delete(key: _key(threadUuid));
      } else {
        await _storage.write(key: _key(threadUuid), value: nodeId);
      }
    } on Object {
      // The choice still applies for this session.
    }
  }
}
