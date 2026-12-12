/// Linked accounts ("connections") and the credential prompts the engine shows.
///
/// None of these ever holds a secret: a credential travels from the user's form to the engine
/// (`POST credentials/{id}/submit`, `PUT connections/{id}/secret`) and is never returned.
library;

List<String> _strings(Object? value) => value is List
    ? <String>[
        for (final Object? item in value)
          if (item is String && item.isNotEmpty) item,
      ]
    : const <String>[];

String? _string(Map<String, dynamic> json, String camel, String snake) {
  final Object? value = json[camel] ?? json[snake];
  return value is String && value.isNotEmpty ? value : null;
}

/// A linked account as listed by `GET connections`.
final class ConnectionEntry {
  const ConnectionEntry({
    required this.id,
    required this.label,
    required this.authKind,
    required this.status,
    this.provider = 'custom',
    this.apiBaseUrl,
    this.allowedHosts = const <String>[],
    this.mcpServer,
    this.toolId,
    this.website,
    this.logoUrl,
    this.identity,
    this.scopes,
  });

  final String id;
  final String label;
  final String provider;

  /// `oauth_mcp`, `api_key`, `bearer`, `basic` or `none`.
  final String authKind;

  /// `ready`, `needs_sign_in`, `needs_credential` or `disabled`.
  final String status;
  final String? apiBaseUrl;
  final List<String> allowedHosts;
  final String? mcpServer;

  /// The MCP server row a browser sign-in goes through (`oauth_mcp` only).
  final String? toolId;
  final String? website;

  /// Engine-relative path of the logo (`connections/{id}/logo`); null when no website is known.
  final String? logoUrl;
  final String? identity;
  final String? scopes;

  bool get isOAuth => authKind == 'oauth_mcp';
  bool get isDisabled => status == 'disabled';
  bool get isReady => status == 'ready';
  bool get needsSignIn => status == 'needs_sign_in';
  bool get needsCredential => status == 'needs_credential';

  /// Whether the user types a stored credential for this connection.
  bool get usesStoredCredential =>
      authKind == 'api_key' || authKind == 'bearer' || authKind == 'basic';

  factory ConnectionEntry.fromJson(Map<String, dynamic> json) =>
      ConnectionEntry(
        id:
            _string(json, 'id', 'id') ??
            (throw const FormatException('Connection id is required.')),
        label: _string(json, 'label', 'label') ?? '',
        provider: _string(json, 'provider', 'provider') ?? 'custom',
        authKind: _string(json, 'authKind', 'auth_kind') ?? 'none',
        status: _string(json, 'status', 'status') ?? 'ready',
        apiBaseUrl: _string(json, 'apiBaseUrl', 'api_base_url'),
        allowedHosts: _strings(json['allowedHosts'] ?? json['allowed_hosts']),
        mcpServer: _string(json, 'mcpServer', 'mcp_server'),
        toolId: _string(json, 'toolId', 'tool_id'),
        website: _string(json, 'website', 'website'),
        logoUrl: _string(json, 'logoUrl', 'logo_url'),
        identity: _string(json, 'identity', 'identity'),
        scopes: _string(json, 'scopes', 'scopes'),
      );
}

/// Body of `POST connections`.
final class ConnectionRequest {
  const ConnectionRequest({
    required this.label,
    required this.authKind,
    this.provider,
    this.apiBaseUrl,
    this.allowedHosts = const <String>[],
    this.headerName,
    this.mcpUrl,
    this.website,
    this.oauthClientId,
    this.scopes,
  });

  final String label;
  final String authKind;

  /// A preset key (`atlassian`, `github`...); fills in URLs, hosts and website.
  final String? provider;
  final String? apiBaseUrl;
  final List<String> allowedHosts;
  final String? headerName;
  final String? mcpUrl;
  final String? website;
  final String? oauthClientId;
  final String? scopes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    'authKind': authKind,
    'provider': ?provider,
    'apiBaseUrl': ?apiBaseUrl,
    if (allowedHosts.isNotEmpty) 'allowedHosts': allowedHosts,
    'headerName': ?headerName,
    'mcpUrl': ?mcpUrl,
    'website': ?website,
    'oauthClientId': ?oauthClientId,
    'scopes': ?scopes,
  };
}

/// A known service from `GET connection-providers`.
final class ConnectionProvider {
  const ConnectionProvider({
    required this.key,
    required this.name,
    this.description = '',
    this.mcpUrl,
    this.apiBaseUrl,
    this.website,
    this.apiAuth = const <String>[],
    this.notes,
  });

  final String key;
  final String name;
  final String description;
  final String? mcpUrl;
  final String? apiBaseUrl;
  final String? website;
  final List<String> apiAuth;
  final String? notes;

  bool get hasMcp => mcpUrl != null;

  factory ConnectionProvider.fromJson(Map<String, dynamic> json) =>
      ConnectionProvider(
        key:
            _string(json, 'key', 'key') ??
            (throw const FormatException('Provider key is required.')),
        name: _string(json, 'name', 'name') ?? '',
        description: _string(json, 'description', 'description') ?? '',
        mcpUrl: _string(json, 'mcpUrl', 'mcp_url'),
        apiBaseUrl: _string(json, 'apiBaseUrl', 'api_base_url'),
        website: _string(json, 'website', 'website'),
        apiAuth: _strings(json['apiAuth'] ?? json['api_auth']),
        notes: _string(json, 'notes', 'notes'),
      );
}

/// The assistant asked for a credential (`credential.request` frame or `GET credentials/pending`).
final class CredentialRequest {
  const CredentialRequest({
    required this.requestId,
    required this.connectionId,
    required this.connectionName,
    required this.authKind,
    this.needsUsername = false,
    this.website,
    this.logoUrl,
    this.expiresAt,
    this.threadUuid,
  });

  final String requestId;
  final String connectionId;
  final String connectionName;
  final String authKind;

  /// Basic authentication needs a username next to the password.
  final bool needsUsername;
  final String? website;
  final String? logoUrl;
  final DateTime? expiresAt;
  final String? threadUuid;

  /// What the secret is called on the form.
  String get secretLabel => switch (authKind) {
    'basic' => 'Password or token',
    'api_key' => 'API key',
    _ => 'Token',
  };

  /// Frame payload (snake_case); `expires_in` seconds are counted from [now].
  static CredentialRequest? tryParseFrame(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final Object? requestId = data['request_id'];
    final Object? connectionId = data['connection_id'];
    if (requestId is! String ||
        requestId.isEmpty ||
        connectionId is! String ||
        connectionId.isEmpty) {
      return null;
    }
    final Object? expires = data['expires_in'];
    return CredentialRequest(
      requestId: requestId,
      connectionId: connectionId,
      connectionName: data['connection_name'] is String
          ? data['connection_name'] as String
          : '',
      authKind: data['auth_kind'] is String
          ? data['auth_kind'] as String
          : 'bearer',
      needsUsername: data['needs_username'] == true,
      website: data['website'] is String ? data['website'] as String : null,
      logoUrl: data['logo_url'] is String ? data['logo_url'] as String : null,
      expiresAt: expires is num
          ? (now ?? DateTime.now()).add(Duration(seconds: expires.toInt()))
          : null,
      threadUuid: data['thread_uuid'] is String
          ? data['thread_uuid'] as String
          : null,
    );
  }

  /// Element of `GET credentials/pending` (camelCase).
  factory CredentialRequest.fromJson(Map<String, dynamic> json, {DateTime? now}) {
    final Object? expires = json['expiresIn'] ?? json['expires_in'];
    return CredentialRequest(
      requestId:
          _string(json, 'requestId', 'request_id') ??
          (throw const FormatException('Credential requestId is required.')),
      connectionId: _string(json, 'connectionId', 'connection_id') ?? '',
      connectionName: _string(json, 'connectionName', 'connection_name') ?? '',
      authKind: _string(json, 'authKind', 'auth_kind') ?? 'bearer',
      needsUsername:
          json['needsUsername'] == true || json['needs_username'] == true,
      website: _string(json, 'website', 'website'),
      logoUrl: _string(json, 'logoUrl', 'logo_url'),
      expiresAt: expires is num
          ? (now ?? DateTime.now()).add(Duration(seconds: expires.toInt()))
          : null,
    );
  }
}
