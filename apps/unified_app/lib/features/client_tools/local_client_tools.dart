import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';

/// A group of tools this app runs for the engine on this device itself (the
/// Android device-control tools, later the desktop ones), as opposed to the
/// browser extension's tools, which a host page runs.
///
/// A provider says what it offers now ([registration]: an empty tool list
/// means "not available", which removes the group on the engine) and tells
/// its listeners when that changes.
abstract interface class LocalClientToolProvider implements Listenable {
  String get group;

  /// The group as it should be registered right now. Empty tools = remove.
  ClientToolGroup get registration;

  /// Runs one tool. The returned map is the tool's JSON result (including
  /// `ok`, `error` and `media`), sent to the engine as the `result` of
  /// `client.tool.result`.
  Future<Map<String, dynamic>> call(
    String toolId,
    Map<String, dynamic> arguments,
  );
}

/// Registers [LocalClientToolProvider]s with the engine socket and answers
/// their `client.tool.request` frames.
///
/// The dashboard controller owns one. It calls [attach] for every new engine
/// socket (so the groups are registered again after a reconnect), [handle]
/// for every client tool request that names a group, and [detach] when the
/// socket goes away.
final class LocalClientToolHost {
  final List<LocalClientToolProvider> _providers = <LocalClientToolProvider>[];
  EngineSocket? _socket;

  /// The registration JSON last sent on the current socket, per group.
  final Map<String, String> _sent = <String, String>{};

  List<LocalClientToolProvider> get providers =>
      List<LocalClientToolProvider>.unmodifiable(_providers);

  /// The provider of type [T], if one was added.
  T? providerOfType<T extends LocalClientToolProvider>() {
    for (final LocalClientToolProvider provider in _providers) {
      if (provider is T) return provider;
    }
    return null;
  }

  void add(LocalClientToolProvider provider) {
    if (_providers.contains(provider)) return;
    _providers.add(provider);
    provider.addListener(_providerChanged);
    _sync();
  }

  void remove(LocalClientToolProvider provider) {
    if (!_providers.remove(provider)) return;
    provider.removeListener(_providerChanged);
  }

  /// A new engine socket: register every group on it, even an empty one (the
  /// engine then knows this client has none).
  void attach(EngineSocket socket) {
    _socket = socket;
    _sent.clear();
    _sync();
  }

  void detach() {
    _socket = null;
    _sent.clear();
  }

  /// Stops listening to every provider (the owner is being disposed).
  void dispose() {
    detach();
    for (final LocalClientToolProvider provider in _providers) {
      provider.removeListener(_providerChanged);
    }
    _providers.clear();
  }

  void _providerChanged() => _sync();

  void _sync() {
    final EngineSocket? socket = _socket;
    if (socket == null) return;
    final List<ClientToolGroup> changed = <ClientToolGroup>[];
    final Map<String, String> next = <String, String>{};
    for (final LocalClientToolProvider provider in _providers) {
      final ClientToolGroup group = provider.registration;
      final String key = group.toRegisterData().toString();
      next[group.group] = key;
      if (_sent[group.group] != key) changed.add(group);
    }
    if (changed.isEmpty) return;
    try {
      socket.registerClientTools(changed);
      _sent.addAll(next);
    } on Object catch (error) {
      debugPrint('Could not register the local tools: $error');
    }
  }

  /// Answers a `client.tool.request` for [group] when a provider owns it.
  /// Returns false when no provider does (the caller then tries the next
  /// kind of client tool).
  Future<bool> handle({
    required EngineSocket socket,
    required String turnId,
    required String requestId,
    required String group,
    required String? toolName,
    required Object? arguments,
  }) async {
    LocalClientToolProvider? owner;
    for (final LocalClientToolProvider provider in _providers) {
      if (provider.group == group) owner = provider;
    }
    if (owner == null) return false;

    void fail(String message) => socket.sendClientToolResult(
      turnId: turnId,
      requestId: requestId,
      ok: false,
      error: message,
    );

    final bool offered =
        toolName != null &&
        owner.registration.tools.any(
          (ClientToolDefinition tool) => tool.id == toolName,
        );
    if (!offered) {
      fail('The tool "$toolName" is not available in "$group" right now.');
      return true;
    }
    if (arguments != null && arguments is! Map) {
      fail('The tool arguments are malformed.');
      return true;
    }
    try {
      final Map<String, dynamic> result = await owner.call(
        toolName,
        arguments == null
            ? const <String, dynamic>{}
            : (arguments as Map<dynamic, dynamic>).cast<String, dynamic>(),
      );
      // The tool's own `ok` / `error` stay inside the result so the engine
      // (and the model) get the stable error codes and any `media`. The frame
      // is only `ok: false` when the call itself could not be made.
      socket.sendClientToolResult(
        turnId: turnId,
        requestId: requestId,
        ok: true,
        result: result,
      );
    } on Object catch (error) {
      fail('$error');
    }
    return true;
  }
}
