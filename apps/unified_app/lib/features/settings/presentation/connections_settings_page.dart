part of 'settings_main_panel.dart';

/// Settings > Connections: the accounts (Jira, GitHub, a mailbox...) the assistant and agents can use.
///
/// A credential typed here goes straight to the engine, which stores it encrypted; it is never
/// shown again and never reaches the assistant. The same accounts can be linked from chat: the
/// assistant opens the sign-in card or a private form instead.
final class _ConnectionsSettingsPage extends StatefulWidget {
  const _ConnectionsSettingsPage({required this.controller});

  final DashboardSettingsController controller;

  @override
  State<_ConnectionsSettingsPage> createState() =>
      _ConnectionsSettingsPageState();
}

final class _ConnectionsSettingsPageState
    extends State<_ConnectionsSettingsPage> {
  String? _expandedId;
  bool _isCreating = false;

  void _startCreating() => setState(() {
    _isCreating = true;
    _expandedId = null;
  });

  void _toggle(String id) => setState(() {
    _isCreating = false;
    _expandedId = _expandedId == id ? null : id;
  });

  void _closeEditor() {
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _expandedId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final DashboardSettingsController controller = widget.controller;
    final bool hasOpenEditor =
        _isCreating ||
        controller.connections.any((ConnectionEntry c) => c.id == _expandedId);
    final RestEngineClient? client = controller.repositoryProvider()?.rest;
    return _SettingsBody(
      title: context.tr('settings.connections.title', 'Connections'),
      children: <Widget>[
        _SettingsToolbar(
          reload: () => unawaited(controller.loadConnections()),
          addLabel: context.tr(
            'settings.connections.new',
            'New connection',
          ),
          add: _startCreating,
        ),
        Text(
          context.tr(
            'settings.connections.intro',
            'Link accounts such as Jira or GitHub so the assistant and your agents can use them. '
                'Passwords, keys and tokens are stored encrypted and are never shown to the assistant. '
                'You can also just ask the assistant in the chat to connect an account.',
          ),
        ),
        if (controller.isLoadingConnections) const LinearProgressIndicator(),
        if (!hasOpenEditor && controller.connectionsError != null)
          AppFormError(error: controller.connectionsError!),
        if (!controller.isLoadingConnections &&
            controller.connections.isEmpty &&
            !_isCreating)
          AppEmptyMessage(
            context.tr(
              'settings.connections.empty',
              'No linked accounts yet. Add one here or ask the assistant to connect it.',
            ),
          ),
        if (_isCreating)
          AppExpansionCard(
            title: context.tr('settings.connections.new', 'New connection'),
            subtitle: context.tr(
              'settings.connections.newSubtitle',
              'Link an account or service',
            ),
            trailingLabel: context.tr(
              'settings.connections.unsaved',
              'unsaved',
            ),
            leading: const AppServiceLogo(name: '+', size: 32),
            expanded: true,
            onToggle: _closeEditor,
            child: _NewConnectionForm(
              controller: controller,
              onDone: _closeEditor,
            ),
          ),
        for (final ConnectionEntry connection in controller.connections)
          AppExpansionCard(
            key: ValueKey<String>('connection-${connection.id}'),
            title: connection.label,
            subtitle: _connectionSubtitle(context, connection),
            trailingLabel: _connectionStatusLabel(context, connection),
            leading: AppServiceLogo(
              name: connection.label,
              size: 32,
              image: engineLogoImage(client, connection.logoUrl),
            ),
            expanded: _expandedId == connection.id,
            onToggle: () => _toggle(connection.id),
            child: _expandedId == connection.id
                ? _ConnectionEditor(
                    key: ValueKey<String>('editor-${connection.id}'),
                    controller: controller,
                    connection: connection,
                    onRemoved: _closeEditor,
                  )
                : null,
          ),
      ],
    );
  }
}

String _authKindLabel(BuildContext context, String kind) => switch (kind) {
  'oauth_mcp' => context.tr(
    'settings.connections.auth.oauthMcp',
    'Browser sign-in (MCP)',
  ),
  'api_key' => context.tr('settings.connections.auth.apiKey', 'API key'),
  'bearer' => context.tr('settings.connections.auth.bearer', 'Bearer token'),
  'basic' => context.tr(
    'settings.connections.auth.basic',
    'Username and password',
  ),
  'none' => context.tr(
    'settings.connections.auth.none',
    'No authentication',
  ),
  _ => kind,
};

String _connectionStatusLabel(
  BuildContext context,
  ConnectionEntry connection,
) => switch (connection.status) {
  'ready' => context.tr('settings.connections.status.ready', 'Connected'),
  'needs_sign_in' => context.tr(
    'settings.connections.status.needsSignIn',
    'Sign-in needed',
  ),
  'needs_credential' => context.tr(
    'settings.connections.status.needsCredential',
    'Credential needed',
  ),
  'disabled' => context.tr('settings.connections.status.disabled', 'Disabled'),
  _ => connection.status,
};

String _connectionSubtitle(BuildContext context, ConnectionEntry connection) =>
    <String>[
  _authKindLabel(context, connection.authKind),
  if (connection.allowedHosts.isNotEmpty) connection.allowedHosts.first,
].join(' · ');

final class _ConnectionEditor extends StatefulWidget {
  const _ConnectionEditor({
    required this.controller,
    required this.connection,
    required this.onRemoved,
    super.key,
  });

  final DashboardSettingsController controller;
  final ConnectionEntry connection;
  final VoidCallback onRemoved;

  @override
  State<_ConnectionEditor> createState() => _ConnectionEditorState();
}

final class _ConnectionEditorState extends State<_ConnectionEditor> {
  bool _isBusy = false;
  Object? _error;
  int _credentialVersion = 0;

  ConnectionEntry get _connection => widget.connection;

  Future<void> _run(Future<bool> Function() action) async {
    setState(() {
      _isBusy = true;
      _error = null;
    });
    final bool ok = await action();
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _error = ok ? null : widget.controller.connectionsError;
    });
  }

  Future<void> _saveCredential(String secret, String? username) => _run(() async {
    final bool ok = await widget.controller.saveConnectionCredential(
      _connection,
      secret: secret,
      username: username,
    );
    if (ok) _credentialVersion++; // clears the typed value from the form
    return ok;
  });

  Future<void> _remove() async {
    final bool confirmed = await showAppConfirmDialog(
      context: context,
      title: context.tr(
        'settings.connections.remove.title',
        'Remove {name}?',
        args: <String, Object?>{'name': _connection.label},
      ),
      message: context.tr(
        'settings.connections.remove.message',
        'Its stored credential and sign-in are deleted and agents lose access. '
            'This cannot be undone.',
      ),
      confirmLabel: context.tr('settings.connections.remove.confirm', 'Remove'),
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(() => widget.controller.deleteConnection(_connection));
    if (mounted && widget.controller.connectionsError == null) {
      widget.onRemoved();
    }
  }

  Widget _detail(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text.rich(
      TextSpan(
        children: <InlineSpan>[
          TextSpan(
            text: '$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          TextSpan(text: value),
        ],
      ),
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ConnectionEntry connection = _connection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppStatusDot(
          status: connection.isReady
              ? AppStatus.connected
              : connection.isDisabled
              ? AppStatus.disconnected
              : AppStatus.connecting,
          label: _connectionStatusLabel(context, connection),
        ),
        const SizedBox(height: 8),
        if (connection.mcpServer != null)
          _detail(
            context,
            context.tr('settings.connections.detail.mcpServer', 'MCP server'),
            connection.mcpServer!,
          ),
        if (connection.apiBaseUrl != null)
          _detail(
            context,
            context.tr('settings.connections.detail.api', 'API'),
            connection.apiBaseUrl!,
          ),
        if (connection.allowedHosts.isNotEmpty)
          _detail(
            context,
            context.tr(
              'settings.connections.detail.allowedHosts',
              'Credential is only sent to',
            ),
            connection.allowedHosts.join(', '),
          ),
        if (connection.website != null)
          _detail(
            context,
            context.tr('settings.connections.detail.website', 'Website'),
            connection.website!,
          ),
        const SizedBox(height: 8),
        if (connection.isOAuth)
          AppButtonRow(
            children: <Widget>[
              if (connection.isReady)
                OutlinedButton(
                  onPressed: _isBusy
                      ? null
                      : () => _run(
                          () => widget.controller.signOutConnection(connection),
                        ),
                  child: Text(
                    context.tr('settings.connections.signOut', 'Sign out'),
                  ),
                ),
              FilledButton(
                key: const ValueKey<String>('connection-sign-in'),
                onPressed: _isBusy || connection.isDisabled
                    ? null
                    : () => _run(
                        () => widget.controller.signInConnection(connection),
                      ),
                child: Text(
                  connection.isReady
                      ? context.tr(
                          'settings.connections.signInAgain',
                          'Sign in again',
                        )
                      : context.tr('settings.connections.signIn', 'Sign in'),
                ),
              ),
            ],
          ),
        if (connection.usesStoredCredential) ...<Widget>[
          AppFieldLabel(
            context.tr('settings.connections.credential', 'Credential'),
          ),
          AppCredentialForm(
            secretLabel: switch (connection.authKind) {
              'api_key' => context.tr(
                'settings.connections.auth.apiKey',
                'API key',
              ),
              'basic' => context.tr(
                'settings.connections.passwordOrToken',
                'Password or token',
              ),
              _ => context.tr('settings.connections.token', 'Token'),
            },
            needsUsername: connection.authKind == 'basic',
            isBusy: _isBusy,
            error: _error,
            resetKey: _credentialVersion,
            submitLabel: connection.needsCredential
                ? context.tr('settings.connections.save', 'Save')
                : context.tr('settings.connections.replace', 'Replace'),
            helperText: context.tr(
              'settings.connections.credentialHelper',
              'Stored encrypted on this engine. It is never shown again and the assistant never sees it.',
            ),
            onSubmit: _saveCredential,
          ),
        ] else if (_error != null)
          AppFormError(error: _error!),
        const SizedBox(height: 8),
        AppSwitchTile(
          title: context.tr('settings.connections.enabled', 'Enabled'),
          subtitle: context.tr(
            'settings.connections.enabledHelp',
            'Turn off to stop every use of this account.',
          ),
          value: !connection.isDisabled,
          onChanged: _isBusy
              ? null
              : (bool value) => _run(
                  () => widget.controller.setConnectionEnabled(
                    connection,
                    enabled: value,
                  ),
                ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton(
            key: const ValueKey<String>('connection-remove'),
            onPressed: _isBusy ? null : _remove,
            child: Text(
              context.tr('settings.connections.remove.confirm', 'Remove'),
            ),
          ),
        ),
      ],
    );
  }
}

/// How a new connection signs in.
const String _viaBrowser = 'Sign in with the browser (MCP server)';
const String _viaApiKey = 'API key';
const String _viaBearer = 'Bearer token';
const String _viaBasic = 'Username and password';
const String _customProvider = 'Other service';

final class _NewConnectionForm extends StatefulWidget {
  const _NewConnectionForm({required this.controller, required this.onDone});

  final DashboardSettingsController controller;
  final VoidCallback onDone;

  @override
  State<_NewConnectionForm> createState() => _NewConnectionFormState();
}

final class _NewConnectionFormState extends State<_NewConnectionForm> {
  final TextEditingController _label = TextEditingController();
  final TextEditingController _mcpUrl = TextEditingController();
  final TextEditingController _apiBase = TextEditingController();
  final TextEditingController _hosts = TextEditingController();
  final TextEditingController _website = TextEditingController();
  final TextEditingController _headerName = TextEditingController();
  final TextEditingController _secret = TextEditingController();
  final TextEditingController _username = TextEditingController();
  String _provider = _customProvider;
  String _via = _viaBearer;
  bool _isSubmitting = false;
  Object? _error;

  List<ConnectionProvider> get _providers => widget.controller.connectionProviders;

  ConnectionProvider? get _preset {
    for (final ConnectionProvider provider in _providers) {
      if (provider.name == _provider) return provider;
    }
    return null;
  }

  List<String> get _viaOptions => <String>[
    if (_preset?.hasMcp ?? true) _viaBrowser,
    _viaBearer,
    _viaApiKey,
    _viaBasic,
  ];

  String get _authKind => switch (_via) {
    _viaBrowser => 'oauth_mcp',
    _viaApiKey => 'api_key',
    _viaBasic => 'basic',
    _ => 'bearer',
  };

  @override
  void dispose() {
    for (final TextEditingController controller in <TextEditingController>[
      _label,
      _mcpUrl,
      _apiBase,
      _hosts,
      _website,
      _headerName,
      _secret,
      _username,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _pickProvider(String name) {
    setState(() {
      _provider = name;
      final ConnectionProvider? preset = _preset;
      _mcpUrl.text = preset?.mcpUrl ?? '';
      _apiBase.text = preset?.apiBaseUrl ?? '';
      _website.text = preset?.website ?? '';
      if (_label.text.trim().isEmpty && preset != null) _label.text = preset.name;
      _via = preset?.hasMcp ?? false ? _viaBrowser : _viaBearer;
    });
  }

  bool get _usesBrowser => _authKind == 'oauth_mcp';

  bool get _canSubmit {
    if (_isSubmitting || _label.text.trim().isEmpty) return false;
    if (_usesBrowser) return _mcpUrl.text.trim().isNotEmpty;
    return _apiBase.text.trim().isNotEmpty;
  }

  Future<void> _submit() async {
    setState(() {
      _isSubmitting = true;
      _error = null;
    });
    final ConnectionProvider? preset = _preset;
    final DashboardSettingsController controller = widget.controller;
    final ConnectionEntry? created = await controller.createConnection(
      ConnectionRequest(
        label: _label.text.trim(),
        authKind: _authKind,
        provider: preset?.key,
        mcpUrl: _usesBrowser ? _nullIfEmpty(_mcpUrl.text) : null,
        apiBaseUrl: _usesBrowser ? null : _nullIfEmpty(_apiBase.text),
        allowedHosts: <String>[
          for (final String line in _hosts.text.split(RegExp(r'[\s,]+')))
            if (line.trim().isNotEmpty) line.trim(),
        ],
        headerName: _authKind == 'api_key' ? _nullIfEmpty(_headerName.text) : null,
        website: _nullIfEmpty(_website.text),
      ),
    );
    if (!mounted) return;
    if (created == null) {
      setState(() {
        _isSubmitting = false;
        _error = controller.connectionsError;
      });
      return;
    }
    if (created.usesStoredCredential && _secret.text.trim().isNotEmpty) {
      final bool stored = await controller.saveConnectionCredential(
        created,
        secret: _secret.text.trim(),
        username: _authKind == 'basic' ? _nullIfEmpty(_username.text) : null,
      );
      if (!mounted) return;
      if (!stored) {
        // The connection exists; finish the credential from its own panel.
        setState(() {
          _isSubmitting = false;
          _error = controller.connectionsError;
        });
        return;
      }
    } else if (created.isOAuth) {
      unawaited(controller.signInConnection(created));
    }
    if (!mounted) return;
    setState(() => _isSubmitting = false);
    widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final List<String> providerNames = <String>[
      _customProvider,
      for (final ConnectionProvider provider in _providers) provider.name,
    ];
    final String? note = _preset?.notes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppDropdown(
          label: context.tr('settings.connections.form.service', 'Service'),
          value: _provider,
          options: providerNames,
          optionLabels: <String, String>{
            _customProvider: context.tr(
              'settings.connections.form.otherService',
              'Other service',
            ),
          },
          enabled: !_isSubmitting,
          onChanged: _pickProvider,
        ),
        const SizedBox(height: 8),
        AppTextField(
          label: context.tr('settings.connections.form.name', 'Name'),
          controller: _label,
          enabled: !_isSubmitting,
          hintText: context.tr(
            'settings.connections.form.nameHint',
            'For example Work Jira',
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        AppDropdown(
          label: context.tr(
            'settings.connections.form.connectWith',
            'Connect with',
          ),
          value: _via,
          options: _viaOptions,
          optionLabels: <String, String>{
            _viaBrowser: context.tr(
              'settings.connections.form.viaBrowser',
              'Sign in with the browser (MCP server)',
            ),
            _viaBearer: context.tr(
              'settings.connections.auth.bearer',
              'Bearer token',
            ),
            _viaApiKey: context.tr(
              'settings.connections.auth.apiKey',
              'API key',
            ),
            _viaBasic: context.tr(
              'settings.connections.auth.basic',
              'Username and password',
            ),
          },
          enabled: !_isSubmitting,
          onChanged: (String value) => setState(() => _via = value),
        ),
        const SizedBox(height: 8),
        if (_usesBrowser)
          AppTextField(
            label: context.tr(
              'settings.connections.form.mcpAddress',
              'MCP server address',
            ),
            controller: _mcpUrl,
            enabled: !_isSubmitting,
            hintText: 'https://…',
            onChanged: (_) => setState(() {}),
          )
        else ...<Widget>[
          AppTextField(
            label: context.tr(
              'settings.connections.form.apiAddress',
              'API address',
            ),
            controller: _apiBase,
            enabled: !_isSubmitting,
            hintText: 'https://api.example.com',
            helperText: context.tr(
              'settings.connections.form.apiAddressHelp',
              'The credential is only ever sent to this address.',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          AppTextField(
            label: context.tr(
              'settings.connections.form.hosts',
              'Other allowed hosts (optional)',
            ),
            controller: _hosts,
            enabled: !_isSubmitting,
            hintText: context.tr(
              'settings.connections.form.hostsHint',
              'One per line, for example *.example.com',
            ),
            minLines: 1,
            maxLines: 3,
          ),
          if (_authKind == 'api_key') ...<Widget>[
            const SizedBox(height: 8),
            AppTextField(
              label: context.tr(
                'settings.connections.form.headerName',
                'Header name (optional)',
              ),
              controller: _headerName,
              enabled: !_isSubmitting,
              hintText: 'X-API-Key',
            ),
          ],
          if (_authKind == 'basic') ...<Widget>[
            const SizedBox(height: 8),
            AppTextField(
              label: context.tr('settings.connections.form.username', 'Username'),
              controller: _username,
              enabled: !_isSubmitting,
              autocorrect: false,
              enableSuggestions: false,
            ),
          ],
          const SizedBox(height: 8),
          AppTextField(
            label: _authKind == 'basic'
                ? context.tr(
                    'settings.connections.passwordOrToken',
                    'Password or token',
                  )
                : context.tr('settings.connections.credential', 'Credential'),
            controller: _secret,
            enabled: !_isSubmitting,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            helperText: context.tr(
              'settings.connections.form.credentialHelp',
              'Optional now: stored encrypted and never shown again. You can add it later.',
            ),
          ),
        ],
        const SizedBox(height: 8),
        AppTextField(
          label: context.tr(
            'settings.connections.form.website',
            'Website (optional)',
          ),
          controller: _website,
          enabled: !_isSubmitting,
          hintText: 'https://example.com',
          helperText: context.tr(
            'settings.connections.form.websiteHelp',
            'Its icon is used as the logo.',
          ),
        ),
        if (note != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(note, style: Theme.of(context).textTheme.bodySmall),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: 8),
          AppFormError(error: _error!),
        ],
        const SizedBox(height: 12),
        AppButtonRow(
          children: <Widget>[
            TextButton(
              onPressed: _isSubmitting ? null : widget.onDone,
              child: Text(context.tr('settings.connections.form.cancel', 'Cancel')),
            ),
            FilledButton(
              key: const ValueKey<String>('connection-create'),
              onPressed: _canSubmit ? _submit : null,
              child: Text(
                _isSubmitting
                    ? context.tr('settings.connections.form.adding', 'Adding…')
                    : context.tr(
                        'settings.connections.form.add',
                        'Add connection',
                      ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
