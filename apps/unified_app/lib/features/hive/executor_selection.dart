import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// One place a task can run (webrtc.md 7.4).
@immutable
final class ExecutorOption {
  const ExecutorOption({
    required this.name,
    this.nodeId,
    this.platform,
    this.tier,
    this.clientId,
  });

  /// Hive node id; null means the engine this app is connected to (default).
  final String? nodeId;
  final String name;
  final String? platform;

  /// Connection tier of an open link (`direct`, `ws-relay`, ...), if any.
  final String? tier;

  /// Id of a connected client (not an engine) whose client-specific tools run
  /// the turn's tool calls. When set, the model still runs on the connected
  /// engine; only the tool calls are routed to this client. Mutually exclusive
  /// with [nodeId].
  final String? clientId;

  bool get isHome => nodeId == null && clientId == null;

  /// A connected client rather than an engine node.
  bool get isClient => clientId != null;

  /// A stable id for this option in the picker: the engine node, the client,
  /// or the empty string for home.
  String get selectionKey =>
      clientId != null ? 'client:$clientId' : (nodeId ?? '');

  String get subtitle => <String>[
    if (isClient) 'client',
    if (platform != null && platform!.isNotEmpty) platform!,
    if (tier != null && tier!.isNotEmpty) tier!,
  ].join(' \u00b7 ');

  @override
  bool operator ==(Object other) =>
      other is ExecutorOption &&
      other.nodeId == nodeId &&
      other.name == name &&
      other.platform == platform &&
      other.tier == tier &&
      other.clientId == clientId;

  @override
  int get hashCode => Object.hash(nodeId, name, platform, tier, clientId);
}

/// A client connected to the engine this app talks to, offered in the composer
/// as a run-on target so a turn's client-specific tools run there.
@immutable
final class ConnectedClient {
  const ConnectedClient({
    required this.id,
    required this.name,
    this.type,
  });

  final String id;
  final String name;

  /// Client type (`browser_extension`, `desktop`, ...), for the subtitle.
  final String? type;

  static ConnectedClient? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final Object? name = raw['name'];
    final Object? type = raw['type'];
    return ConnectedClient(
      id: id,
      name: name is String && name.isNotEmpty ? name : id,
      type: type is String && type.isNotEmpty ? type : null,
    );
  }
}

/// Source of executor choices for the composer and the devices page.
abstract interface class ExecutorDirectory implements Listenable {
  /// Home engine first, other active online full nodes, then connected clients
  /// (which run only the turn's client tools, not the model).
  List<ExecutorOption> get options;

  /// Display name for [nodeId] (a node of the hive), or null when unknown.
  String? nameOf(String nodeId);

  /// Display name for a connected client id, or null when unknown.
  String? clientNameOf(String clientId);

  /// Replaces the connected-client run-on targets (from a live
  /// `clients.changed` engine frame), so the composer picker updates at once.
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
