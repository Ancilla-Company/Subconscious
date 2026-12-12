import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../dashboard/controller/dashboard_controller.dart';
import '../../tools/presentation/tool_policy_list.dart';
import 'agent_workflow_section.dart';

/// The main panel of the Agents section: the form of the selected agent, the
/// form for a new one, or a hint when neither is open. Built from the shared
/// form kit like every other settings form.
final class AgentMainPanel extends StatelessWidget {
  const AgentMainPanel({required this.controller, super.key});

  final DashboardController controller;

  @override
  Widget build(BuildContext context) {
    if (controller.isCreatingAgent) {
      return _AgentForm(key: const ValueKey<String>('new'), controller: controller);
    }
    final AgentInfo? agent = controller.selectedAgent;
    if (agent == null) {
      return ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: Center(
          child: Text(
            context.tr(
              'agents.panel.selectHint',
              'Select an agent to edit it, or create a new one.',
            ),
          ),
        ),
      );
    }
    return _AgentForm(
      key: ValueKey<String>(agent.uuid),
      controller: controller,
      agent: agent,
    );
  }
}

final class _AgentForm extends StatefulWidget {
  const _AgentForm({required this.controller, this.agent, super.key});

  final DashboardController controller;

  /// Null while creating.
  final AgentInfo? agent;

  @override
  State<_AgentForm> createState() => _AgentFormState();
}

final class _AgentFormState extends State<_AgentForm> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _instructionsController = TextEditingController();
  List<ModelInfo> _models = const <ModelInfo>[];
  ToolCatalog? _catalog;
  String? _modelId;

  /// The workspace the agent belongs to; empty for an account-wide agent.
  String _scope = '';
  bool _enabled = true;

  /// Off: the agent uses the workspace's tool policy and approval rules.
  bool _customize = false;
  Map<String, dynamic> _rawTools = <String, dynamic>{};
  Map<String, dynamic> _rawApproval = <String, dynamic>{};
  Map<String, bool> _builtinGroups = <String, bool>{};
  Map<String, Map<String, bool>> _builtinTools = <String, Map<String, bool>>{};
  Map<String, bool> _configuredTools = <String, bool>{};
  bool _builtinEnabled = true;
  bool _configuredEnabled = true;
  bool _approveCreate = true;
  bool _approveRead = true;
  bool _approveUpdate = true;
  bool _approveDelete = true;
  bool _isSynchronizing = false;
  bool _isLoadingOptions = true;
  bool _isSaving = false;
  bool _isDeleting = false;
  Object? _error;
  late String _savedSignature;

  AgentInfo? get _agent => widget.agent;
  bool get _isNew => _agent == null;
  bool get _isBusy => _isSaving || _isDeleting;
  String get _name => _nameController.text.trim();
  bool get _isDirty => _signature() != _savedSignature;
  bool get _canSave =>
      widget.controller.isConnected &&
      !_isBusy &&
      _name.isNotEmpty &&
      (_isNew || _isDirty);

  @override
  void initState() {
    super.initState();
    _loadFrom(_agent);
    for (final TextEditingController controller in <TextEditingController>[
      _nameController,
      _descriptionController,
      _instructionsController,
    ]) {
      controller.addListener(_onFieldChanged);
    }
    unawaited(_loadOptions());
  }

  @override
  void didUpdateWidget(covariant _AgentForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A reload (another device, the assistant) brings a new copy of the agent.
    // Unsaved edits win over it.
    if (!identical(oldWidget.agent, widget.agent) && !_isDirty) {
      setState(() => _loadFrom(_agent));
    }
  }

  Workspace? _workspace(String uuid) {
    for (final Workspace workspace in widget.controller.workspaces) {
      if (workspace.uuid == uuid) return workspace;
    }
    return null;
  }

  void _loadFrom(AgentInfo? agent) {
    _isSynchronizing = true;
    _nameController.text = agent?.name ?? '';
    _descriptionController.text = agent?.description ?? '';
    _instructionsController.text = agent?.instructions ?? '';
    _modelId = agent?.defaultModelId;
    _scope = agent == null
        ? widget.controller.activeWorkspace?.uuid ?? ''
        : agent.workspaceUuid ?? '';
    _enabled = agent?.enabled ?? true;
    _customize =
        agent != null &&
        (agent.toolsConfig != null || agent.approvalConfig != null);
    _rebase(agent);
    _isSynchronizing = false;
    _savedSignature = _signature();
  }

  /// Takes the tool policy and approval rules to edit from the agent, or from
  /// the workspace it belongs to while it has none of its own.
  void _rebase(AgentInfo? agent) {
    final Workspace? workspace = _scope.isEmpty ? null : _workspace(_scope);
    _rawTools = _decode(agent?.toolsConfig ?? workspace?.toolsConfig);
    _rawApproval = _decode(agent?.approvalConfig ?? workspace?.approvalConfig);
    _builtinEnabled = _readBool(_rawTools, 'builtin_enabled', fallback: true);
    _configuredEnabled = _readBool(
      _rawTools,
      'configured_enabled',
      fallback: true,
    );
    _approveCreate = _readBool(_rawApproval, 'create', fallback: true);
    _approveRead = _readBool(_rawApproval, 'read', fallback: true);
    _approveUpdate = _readBool(_rawApproval, 'update', fallback: true);
    _approveDelete = _readBool(_rawApproval, 'delete', fallback: true);
    if (_catalog case final ToolCatalog catalog) _populateToolPolicy(catalog);
  }

  Future<void> _loadOptions() async {
    final EngineRepository? repository = widget.controller.repository;
    if (repository == null) {
      if (mounted) {
        setState(() {
          _isLoadingOptions = false;
          _error = StateError(
            context.tr(
              'agents.panel.engineNotConnected',
              'The Subconscious engine is not connected.',
            ),
          );
        });
      }
      return;
    }
    Object? loadError;
    List<ModelInfo> models = const <ModelInfo>[];
    ToolCatalog? catalog;
    try {
      models = await repository.listModels();
    } on Object catch (error) {
      loadError = error;
    }
    try {
      catalog = await repository.rest.listToolCatalog();
    } on Object catch (error) {
      loadError ??= error;
    }
    if (!mounted) return;
    final bool wasDirty = _isDirty;
    setState(() {
      _models = models;
      _catalog = catalog;
      if (catalog != null) _populateToolPolicy(catalog);
      _isLoadingOptions = false;
      _error = loadError;
      if (!wasDirty) _savedSignature = _signature();
    });
  }

  void _populateToolPolicy(ToolCatalog catalog) {
    final Map<String, dynamic> builtin = _objectValue(_rawTools['builtin']);
    _builtinGroups = <String, bool>{};
    _builtinTools = <String, Map<String, bool>>{};
    for (final MapEntry<String, List<BuiltinToolCatalogEntry>> group
        in catalog.builtin.entries) {
      final Map<String, dynamic> groupConfig = _objectValue(builtin[group.key]);
      final Map<String, dynamic> tools = _objectValue(groupConfig['tools']);
      _builtinGroups[group.key] = _readBool(
        groupConfig,
        'enabled',
        fallback: true,
      );
      _builtinTools[group.key] = <String, bool>{
        for (final BuiltinToolCatalogEntry tool in group.value)
          tool.name: _readBool(tools, tool.name, fallback: true),
      };
    }
    final Map<String, dynamic> configured = _objectValue(
      _rawTools['configured'],
    );
    _configuredTools = <String, bool>{
      for (final ToolRegistryEntry tool in catalog.configured)
        tool.uuid: _readBool(configured, tool.uuid, fallback: true),
    };
  }

  void _onFieldChanged() {
    if (!_isSynchronizing && mounted) setState(() => _error = null);
  }

  void _change(VoidCallback update) {
    setState(() {
      update();
      _error = null;
    });
  }

  String _serializeApproval() {
    final Map<String, dynamic> value = _deepCopy(_rawApproval)
      ..remove('query')
      ..remove('mutation')
      ..['create'] = _approveCreate
      ..['read'] = _approveRead
      ..['update'] = _approveUpdate
      ..['delete'] = _approveDelete;
    return jsonEncode(value);
  }

  String _serializeTools() {
    final Map<String, dynamic> value = _deepCopy(_rawTools)
      ..['builtin_enabled'] = _builtinEnabled
      ..['configured_enabled'] = _configuredEnabled;
    final Map<String, dynamic> builtin = _objectValue(value['builtin']);
    for (final String slug in _builtinGroups.keys) {
      final Map<String, dynamic> group = _objectValue(builtin[slug])
        ..['enabled'] = _builtinGroups[slug];
      final Map<String, dynamic> tools = _objectValue(group['tools']);
      for (final MapEntry<String, bool> tool
          in (_builtinTools[slug] ?? const <String, bool>{}).entries) {
        tools[tool.key] = tool.value;
      }
      group['tools'] = tools;
      builtin[slug] = group;
    }
    value['builtin'] = builtin;
    final Map<String, dynamic> configured = _objectValue(value['configured']);
    for (final MapEntry<String, bool> tool in _configuredTools.entries) {
      configured[tool.key] = tool.value;
    }
    value['configured'] = configured;
    return jsonEncode(value);
  }

  String _signature() => jsonEncode(<String, dynamic>{
    'name': _name,
    'description': _descriptionController.text.trim(),
    'instructions': _instructionsController.text.trim(),
    'model': _modelId,
    'scope': _scope,
    'enabled': _enabled,
    'customize': _customize,
    'approve': <bool>[
      _approveCreate,
      _approveRead,
      _approveUpdate,
      _approveDelete,
    ],
    'builtinEnabled': _builtinEnabled,
    'configuredEnabled': _configuredEnabled,
    'builtinGroups': _builtinGroups,
    'builtinTools': _builtinTools,
    'configuredTools': _configuredTools,
  });

  AgentRequest _request() {
    final String description = _descriptionController.text.trim();
    final String instructions = _instructionsController.text.trim();
    return AgentRequest(
      name: _name,
      description: description.isEmpty ? null : description,
      instructions: instructions.isEmpty ? null : instructions,
      defaultModelId: _modelId,
      toolsConfig: _customize ? _serializeTools() : null,
      approvalConfig: _customize ? _serializeApproval() : null,
      // An update sends every field, and this form does not edit the workflow
      // or skills (their own sections do), so carry them through unchanged.
      graphConfig: _agent?.graphConfig,
      skillsConfig: _agent?.skillsConfig,
      workspaceUuid: _scope.isEmpty ? null : _scope,
      enabled: _enabled,
    );
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      final AgentInfo? agent = _agent;
      if (agent == null) {
        await widget.controller.createAgent(_request());
      } else {
        await widget.controller.updateAgent(agent, _request());
        if (mounted) _savedSignature = _signature();
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _openChat() async {
    final AgentInfo? agent = _agent;
    if (agent == null || _isBusy || !widget.controller.isConnected) return;
    try {
      await widget.controller.openAgentChat(agent);
    } on Object catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'agents.panel.openChatFailed',
            "Couldn't open a chat: {error}",
            args: <String, Object?>{'error': describe(error)},
          ),
          isError: true,
        );
      }
    }
  }

  Future<void> _confirmDelete() async {
    final AgentInfo? agent = _agent;
    if (agent == null || _isBusy || !widget.controller.isConnected) return;
    final bool confirmed =
        await showAppDialog<bool>(
          context: context,
          builder: (BuildContext context) => AppDialog(
            title: context.tr('agents.panel.deleteTitle', 'Delete agent?'),
            content: Text(
              context.tr(
                'agents.panel.deleteMessage',
                'Delete “{name}”? This cannot be undone.',
                args: <String, Object?>{'name': agent.name},
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.tr('agents.panel.cancel', 'Cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.tr('agents.panel.delete', 'Delete')),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    setState(() {
      _isDeleting = true;
      _error = null;
    });
    try {
      await widget.controller.deleteAgent(agent);
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _isDeleting = false;
          _error = error;
        });
      }
    }
  }

  @override
  void dispose() {
    for (final TextEditingController controller in <TextEditingController>[
      _nameController,
      _descriptionController,
      _instructionsController,
    ]) {
      controller
        ..removeListener(_onFieldChanged)
        ..dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // A Material (not a ColoredBox) so the switch tiles can paint on it.
    return Material(
      color: colors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildHeader(context),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 750),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      AppTextField(
                        label: context.tr('agents.panel.name', 'Name'),
                        controller: _nameController,
                        enabled: !_isBusy,
                        autofocus: _isNew,
                        textInputAction: TextInputAction.next,
                        hintText: context.tr(
                          'agents.panel.nameHint',
                          'Agent name',
                        ),
                      ),
                      AppTextField(
                        label: context.tr(
                          'agents.panel.description',
                          'Description',
                        ),
                        controller: _descriptionController,
                        enabled: !_isBusy,
                        minLines: 2,
                        maxLines: 4,
                        hintText: context.tr(
                          'agents.panel.descriptionHint',
                          'What this agent is for',
                        ),
                      ),
                      AppTextField(
                        label: context.tr(
                          'agents.panel.instructions',
                          'Instructions',
                        ),
                        controller: _instructionsController,
                        enabled: !_isBusy,
                        minLines: 6,
                        maxLines: 16,
                        hintText: context.tr(
                          'agents.panel.instructionsHint',
                          'How this agent should behave',
                        ),
                      ),
                      AppFieldLabel(
                        context.tr('agents.panel.defaultModel', 'Default model'),
                      ),
                      _buildModelPicker(),
                      AppFieldLabel(
                        context.tr('agents.panel.availableIn', 'Available in'),
                      ),
                      _buildScopePicker(),
                      AppSwitchTile(
                        title: context.tr('agents.panel.enabled', 'Enabled'),
                        value: _enabled,
                        onChanged: _isBusy
                            ? null
                            : (bool value) => _change(() => _enabled = value),
                      ),
                      AppSwitchTile(
                        title: context.tr(
                          'agents.panel.customize',
                          'Customize tools and permissions',
                        ),
                        subtitle: _customize
                            ? context.tr(
                                'agents.panel.customizeOn',
                                'This agent has its own tool allow list and approval rules.',
                              )
                            : context.tr(
                                'agents.panel.customizeOff',
                                'Off: use the tool policy and approval rules of the workspace.',
                              ),
                        value: _customize,
                        onChanged: _isBusy
                            ? null
                            : (bool value) => _change(() {
                                _customize = value;
                                if (value) _rebase(_agent);
                              }),
                      ),
                      if (_customize) ..._buildPolicy(context, colors),
                      AppSectionHeading(
                        title: context.tr('agents.panel.workflow', 'Workflow'),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        context.tr(
                          'agents.panel.workflowHelp',
                          'The steps that guide this agent through its job. '
                              'Every turn, chat or triggered, follows them.',
                        ),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 8),
                      if (_agent case final AgentInfo agent) ...<Widget>[
                        AgentWorkflowSection(
                          rest: () => widget.controller.repository?.rest,
                          saveAgent: widget.controller.updateAgent,
                          agent: agent,
                        ),
                        AppSectionHeading(
                          title: context.tr('agents.panel.skills', 'Skills'),
                        ),
                        const SizedBox(height: 8),
                        AgentSkillsSection(
                          rest: () => widget.controller.repository?.rest,
                          saveAgent: widget.controller.updateAgent,
                          agent: agent,
                        ),
                      ] else
                        AppEmptyMessage(
                          context.tr(
                            'agents.panel.saveFirstWorkflow',
                            'Save the agent first, then give it a workflow and '
                                'skills.',
                          ),
                        ),
                      AppSectionHeading(
                        title: context.tr('agents.panel.triggers', 'Triggers'),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        context.tr(
                          'agents.panel.triggersHelp',
                          'Run this agent unattended: on a schedule, in a loop, '
                              'or from an internal event.',
                        ),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 8),
                      if (_agent case final AgentInfo agent)
                        _AgentTriggersSection(
                          controller: widget.controller,
                          agent: agent,
                        )
                      else
                        AppEmptyMessage(
                          context.tr(
                            'agents.panel.saveFirstTriggers',
                            'Save the agent first, then add triggers to run it '
                                'automatically.',
                          ),
                        ),
                      if (_agent case final AgentInfo agent) ...<Widget>[
                        const SizedBox(height: 20),
                        _buildMetadata(agent),
                      ],
                      if (_error case final Object error)
                        AppFormError(
                          error: context.tr(
                            'agents.panel.operationFailed',
                            'Agent operation failed: {error}',
                            args: <String, Object?>{'error': describe(error)},
                          ),
                        ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildPolicy(BuildContext context, ColorScheme colors) =>
      <Widget>[
        AppFieldLabel(
          context.tr('agents.panel.requireApproval', 'Require approval'),
        ),
        AppSwitchTile(
          title: context.tr('agents.panel.approveCreate', 'Create'),
          value: _approveCreate,
          onChanged: _isBusy
              ? null
              : (bool value) => _change(() => _approveCreate = value),
        ),
        AppSwitchTile(
          title: context.tr('agents.panel.approveRead', 'Read'),
          value: _approveRead,
          onChanged: _isBusy
              ? null
              : (bool value) => _change(() => _approveRead = value),
        ),
        AppSwitchTile(
          title: context.tr('agents.panel.approveUpdate', 'Update'),
          value: _approveUpdate,
          onChanged: _isBusy
              ? null
              : (bool value) => _change(() => _approveUpdate = value),
        ),
        AppSwitchTile(
          title: context.tr('agents.panel.approveDelete', 'Delete'),
          value: _approveDelete,
          onChanged: _isBusy
              ? null
              : (bool value) => _change(() => _approveDelete = value),
        ),
        AppFieldLabel(
          context.tr('agents.panel.toolAllowList', 'Tool allow list'),
        ),
        Text(
          context.tr(
            'agents.panel.toolAllowListHelp',
            'Choose the built-in tool groups and individual functions this agent may use.',
          ),
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        if (_isLoadingOptions)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ToolPolicyList(
          catalog: _catalog,
          editable: !_isBusy,
          builtinInitiallyExpanded: false,
          builtinEnabled: _builtinEnabled,
          configuredEnabled: _configuredEnabled,
          builtinGroups: _builtinGroups,
          builtinTools: _builtinTools,
          configuredTools: _configuredTools,
          onBuiltinEnabled: (bool value) =>
              _change(() => _builtinEnabled = value),
          onConfiguredEnabled: (bool value) =>
              _change(() => _configuredEnabled = value),
          onGroupChanged: (String group, bool value) =>
              _change(() => _builtinGroups[group] = value),
          onBuiltinToolChanged: (String group, String tool, bool value) =>
              _change(() => _builtinTools[group]![tool] = value),
          onConfiguredToolChanged: (String uuid, bool value) =>
              _change(() => _configuredTools[uuid] = value),
        ),
      ];

  Widget _buildHeader(BuildContext context) => SizedBox(
    height: 56,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Align(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 750),
          child: Row(
            children: <Widget>[
              Expanded(
                // The panel's one level-1 heading.
                child: AppHeading(
                  _isNew
                      ? context.tr('agents.panel.newAgent', 'New agent')
                      : context.tr('agents.panel.editAgent', 'Edit agent'),
                  level: 1,
                ),
              ),
              if (_isNew)
                AppIconButton(
                  outlined: true,
                  tooltip: context.tr(
                    'agents.panel.cancelCreation',
                    'Cancel agent creation',
                  ),
                  onPressed: _isBusy
                      ? null
                      : widget.controller.cancelAgentCreation,
                  icon: FluentIcons.dismiss_20_regular,
                )
              else ...<Widget>[
                AppIconButton(
                  outlined: true,
                  tooltip: context.tr(
                    'agents.panel.openChat',
                    'Open chat with this agent',
                  ),
                  onPressed: _isBusy || !widget.controller.isConnected
                      ? null
                      : _openChat,
                  icon: FluentIcons.chat_20_regular,
                ),
                AppSpacing.controlGap,
                AppIconButton(
                  outlined: true,
                  tooltip: context.tr('agents.panel.deleteAgent', 'Delete agent'),
                  onPressed: _isBusy || !widget.controller.isConnected
                      ? null
                      : _confirmDelete,
                  destructive: true,
                  busy: _isDeleting,
                  icon: FluentIcons.delete_20_regular,
                ),
              ],
              AppSpacing.controlGap,
              AppIconButton(
                outlined: true,
                tooltip: _isNew
                    ? context.tr('agents.panel.createAgent', 'Create agent')
                    : context.tr('agents.panel.saveAgent', 'Save agent'),
                onPressed: _canSave ? _save : null,
                busy: _isSaving,
                icon: _isNew
                    ? FluentIcons.add_20_regular
                    : FluentIcons.save_20_regular,
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildModelPicker() {
    final String? value = _modelId?.trim().isNotEmpty ?? false
        ? _modelId
        : null;
    final bool known = _models.any((ModelInfo model) => model.id == value);
    return AppDropdownField<String>(
      key: ValueKey<String>('model:${value ?? ''}'),
      value: value ?? '',
      items: <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(
          value: '',
          child: Text(
            context.tr('agents.panel.workspaceDefault', 'Workspace default'),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (value != null && !known)
          DropdownMenuItem<String>(
            value: value,
            child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        for (final ModelInfo model in _models.where(
          (ModelInfo m) => m.isChatModel,
        ))
          DropdownMenuItem<String>(
            value: model.id,
            child: Text(model.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _isBusy
          ? null
          : (String? selected) {
              if (selected == null) return;
              _change(() => _modelId = selected.isEmpty ? null : selected);
            },
    );
  }

  Widget _buildScopePicker() {
    final List<Workspace> workspaces = widget.controller.workspaces;
    final bool known =
        _scope.isEmpty || workspaces.any((Workspace w) => w.uuid == _scope);
    return AppDropdownField<String>(
      key: ValueKey<String>('scope:$_scope'),
      value: _scope,
      items: <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(
          value: '',
          child: Text(
            context.tr(
              'agents.panel.everyWorkspace',
              'Every workspace (account-wide)',
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (!known)
          DropdownMenuItem<String>(
            value: _scope,
            child: Text(
              context.tr('agents.panel.unknownWorkspace', 'Unknown workspace'),
            ),
          ),
        for (final Workspace workspace in workspaces)
          DropdownMenuItem<String>(
            value: workspace.uuid,
            child: Text(
              context.tr(
                'agents.panel.onlyWorkspace',
                'Only {name}',
                args: <String, Object?>{'name': workspace.name},
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: _isBusy
          ? null
          : (String? selected) {
              if (selected == null) return;
              _change(() {
                _scope = selected;
                // Without settings of its own the agent follows the workspace.
                if (!_customize) _rebase(_agent);
              });
            },
    );
  }

  Widget _buildMetadata(AgentInfo agent) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      AppFieldLabel(context.tr('agents.panel.uuid', 'UUID')),
      AppFieldRow(
        field: AppTextField(
          key: ValueKey<String>(agent.uuid),
          initialValue: agent.uuid,
          readOnly: true,
        ),
        actions: <Widget>[
          AppIconButton(
            outlined: true,
            tooltip: context.tr('agents.panel.copyUuid', 'Copy agent UUID'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: agent.uuid));
              if (mounted) {
                showAppSnack(
                  context,
                  context.tr('agents.panel.uuidCopied', 'Agent UUID copied'),
                );
              }
            },
            icon: FluentIcons.copy_20_regular,
          ),
        ],
      ),
      const SizedBox(height: 16),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppFieldLabel(context.tr('agents.panel.created', 'Created')),
                Text(_formatDate(agent.createdAt)),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppFieldLabel(context.tr('agents.panel.updated', 'Updated')),
                Text(_formatDate(agent.updatedAt)),
              ],
            ),
          ),
        ],
      ),
    ],
  );

  static String describe(Object error) =>
      error is StateError ? error.message.toString() : '$error';

  static Map<String, dynamic> _decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <String, dynamic>{};
    try {
      return _objectValue(jsonDecode(raw));
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  static Map<String, dynamic> _objectValue(Object? value) => value is Map
      ? value.map((Object? key, Object? item) => MapEntry('$key', item))
      : <String, dynamic>{};

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> value) =>
      _objectValue(jsonDecode(jsonEncode(value)));

  static bool _readBool(
    Map<String, dynamic> value,
    String key, {
    required bool fallback,
  }) => value[key] is bool ? value[key] as bool : fallback;

  static String _formatDate(DateTime? value) {
    if (value == null) return '—';
    final DateTime local = value.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }
}

/// The triggers of one saved agent: a row per trigger with edit, run-now and
/// delete actions, an "Add trigger" button, and an empty hint when there are
/// none. Built entirely from the shared form kit. The editor is
/// [_TriggerEditorDialog].
final class _AgentTriggersSection extends StatefulWidget {
  const _AgentTriggersSection({required this.controller, required this.agent});

  final DashboardController controller;
  final AgentInfo agent;

  @override
  State<_AgentTriggersSection> createState() => _AgentTriggersSectionState();
}

final class _AgentTriggersSectionState extends State<_AgentTriggersSection> {
  List<TriggerInfo> _triggers = const <TriggerInfo>[];
  bool _isLoading = true;
  bool _isBusy = false;
  Object? _error;
  int _loadVersion = 0;

  RestEngineClient? get _rest => widget.controller.repository?.rest;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _AgentTriggersSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agent.uuid != widget.agent.uuid) unawaited(_load());
  }

  Future<void> _load() async {
    final RestEngineClient? rest = _rest;
    final int version = ++_loadVersion;
    if (rest == null) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = StateError(
            context.tr(
              'agents.triggers.engineNotConnected',
              'The Subconscious engine is not connected.',
            ),
          );
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final List<TriggerInfo> loaded = await rest
          .listTriggers(widget.agent.uuid)
          .timeout(DashboardController.requestTimeout);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _triggers = loaded;
        _isLoading = false;
      });
    } on Object catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _addOrEdit([TriggerInfo? trigger]) async {
    final RestEngineClient? rest = _rest;
    if (rest == null || _isBusy) return;
    final TriggerRequest? request = await showAppDialog<TriggerRequest>(
      context: context,
      builder: (BuildContext context) =>
          _TriggerEditorDialog(trigger: trigger),
    );
    if (request == null || !mounted) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      if (trigger == null) {
        await rest
            .createTrigger(widget.agent.uuid, request)
            .timeout(DashboardController.requestTimeout);
      } else {
        await rest
            .updateTrigger(
              agentUuid: widget.agent.uuid,
              triggerId: trigger.uuid,
              trigger: request,
            )
            .timeout(DashboardController.requestTimeout);
      }
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _delete(TriggerInfo trigger) async {
    final RestEngineClient? rest = _rest;
    if (rest == null || _isBusy) return;
    final bool confirmed = await showAppConfirmDialog(
      context: context,
      title: context.tr('agents.triggers.deleteTitle', 'Delete trigger?'),
      message: context.tr(
        'agents.triggers.deleteMessage',
        'Delete “{name}”? This cannot be undone.',
        args: <String, Object?>{'name': trigger.name ?? trigger.kind},
      ),
      confirmLabel: context.tr('agents.triggers.delete', 'Delete'),
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await rest
          .deleteTrigger(widget.agent.uuid, trigger.uuid)
          .timeout(DashboardController.requestTimeout);
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _fire(TriggerInfo trigger) async {
    final RestEngineClient? rest = _rest;
    if (rest == null || _isBusy) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      final Map<String, dynamic> outcome = await rest
          .fireTrigger(widget.agent.uuid, trigger.uuid)
          .timeout(DashboardController.requestTimeout);
      if (mounted) {
        showAppSnack(context, _describeOutcome(context, trigger, outcome));
      }
      await _load();
    } on Object catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr(
            'agents.triggers.runFailed',
            "Couldn't run the trigger: {error}",
            args: <String, Object?>{'error': _AgentFormState.describe(error)},
          ),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  static String _describeOutcome(
    BuildContext context,
    TriggerInfo trigger,
    Map<String, dynamic> outcome,
  ) {
    final String name = trigger.name ?? trigger.kind;
    final Object? status = outcome['status'] ?? outcome['outcome'];
    if (status is String && status.isNotEmpty) {
      return context.tr(
        'agents.triggers.ranStatus',
        'Ran “{name}”: {status}',
        args: <String, Object?>{'name': name, 'status': status},
      );
    }
    return context.tr(
      'agents.triggers.ran',
      'Ran “{name}”.',
      args: <String, Object?>{'name': name},
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_isLoading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (_triggers.isEmpty)
          AppEmptyMessage(
            context.tr('agents.triggers.none', 'No triggers yet.'),
          )
        else
          for (final TriggerInfo trigger in _triggers)
            AppListRow(
              flush: true,
              trailingInteractive: true,
              leading: Icon(_triggerIcon(trigger.kind)),
              title: trigger.name?.trim().isNotEmpty ?? false
                  ? trigger.name!
                  : _triggerKindLabel(context, trigger.kind),
              subtitle: _triggerSummary(context, trigger),
              onTap: _isBusy ? null : () => unawaited(_addOrEdit(trigger)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (!trigger.enabled)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: AppBadge(context.tr('agents.triggers.off', 'Off')),
                    ),
                  AppIconButton(
                    size: AppIconButtonSize.small,
                    tooltip: context.tr('agents.triggers.runNow', 'Run now'),
                    icon: FluentIcons.play_20_regular,
                    onPressed: _isBusy ? null : () => unawaited(_fire(trigger)),
                  ),
                  AppIconButton(
                    size: AppIconButtonSize.small,
                    tooltip: context.tr(
                      'agents.triggers.edit',
                      'Edit trigger',
                    ),
                    icon: FluentIcons.edit_20_regular,
                    onPressed: _isBusy
                        ? null
                        : () => unawaited(_addOrEdit(trigger)),
                  ),
                  AppIconButton(
                    size: AppIconButtonSize.small,
                    tooltip: context.tr(
                      'agents.triggers.deleteTooltip',
                      'Delete trigger',
                    ),
                    icon: FluentIcons.delete_20_regular,
                    destructive: true,
                    onPressed: _isBusy
                        ? null
                        : () => unawaited(_delete(trigger)),
                  ),
                ],
              ),
            ),
        if (_error case final Object error)
          AppFormError(
            error: context.tr(
              'agents.triggers.operationFailed',
              'Trigger operation failed: {error}',
              args: <String, Object?>{'error': _AgentFormState.describe(error)},
            ),
          ),
        const SizedBox(height: 8),
        AppButtonRow(
          children: <Widget>[
            FilledButton.icon(
              onPressed: _isBusy ? null : () => unawaited(_addOrEdit()),
              icon: const Icon(FluentIcons.add_20_regular, size: 18),
              label: Text(context.tr('agents.triggers.add', 'Add trigger')),
            ),
          ],
        ),
        // A thin divider under the actions keeps the section apart from the
        // metadata below it.
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Divider(height: 1, color: colors.outlineVariant),
        ),
      ],
    );
  }

  static IconData _triggerIcon(String kind) => switch (kind) {
    'schedule' => FluentIcons.calendar_clock_20_regular,
    'loop' => FluentIcons.arrow_repeat_all_20_regular,
    'external' => FluentIcons.flash_20_regular,
    _ => FluentIcons.bot_20_regular,
  };

  static String _triggerKindLabel(BuildContext context, String kind) =>
      switch (kind) {
        'schedule' => context.tr('agents.triggers.kindSchedule', 'Schedule'),
        'loop' => context.tr('agents.triggers.kindLoop', 'Loop'),
        'external' => context.tr(
          'agents.triggers.kindExternal',
          'External event',
        ),
        _ => kind,
      };

  /// A one-line summary of the trigger's kind and spec for the row subtitle.
  static String _triggerSummary(BuildContext context, TriggerInfo trigger) {
    final Map<String, dynamic> spec = _decodeSpec(trigger.spec);
    final String detail = switch (trigger.kind) {
      'schedule' => _scheduleSummary(context, spec),
      'loop' => context.tr('agents.triggers.summaryLoop', 'loop'),
      'external' => context.tr(
        'agents.triggers.summaryEvent',
        'event {name}',
        args: <String, Object?>{
          'name': (spec['event'] as String?)?.trim().isNotEmpty ?? false
              ? spec['event']
              : context.tr('agents.triggers.anyEvent', '(any)'),
        },
      ),
      _ => trigger.kind,
    };
    final String status = trigger.enabled
        ? context.tr('agents.triggers.statusEnabled', 'enabled')
        : context.tr('agents.triggers.statusDisabled', 'disabled');
    return '${_triggerKindLabel(context, trigger.kind)} · $detail · $status';
  }

  static String _scheduleSummary(
    BuildContext context,
    Map<String, dynamic> spec,
  ) {
    switch (spec['mode']) {
      case 'interval':
        final Object? seconds = spec['seconds'];
        return context.tr(
          'agents.triggers.summaryEvery',
          'every {seconds}s',
          args: <String, Object?>{
            'seconds': seconds is num ? seconds.toInt() : '?',
          },
        );
      case 'cron':
        return 'cron ${spec['expr'] ?? ''}'.trim();
      case 'at':
        final String iso = spec['iso'] as String? ?? '';
        final String repeat = spec['repeat'] as String? ?? 'none';
        return repeat == 'none'
            ? context.tr(
                'agents.triggers.summaryAt',
                'at {iso}',
                args: <String, Object?>{'iso': iso},
              )
            : context.tr(
                'agents.triggers.summaryAtRepeat',
                'at {iso} ({repeat})',
                args: <String, Object?>{'iso': iso, 'repeat': repeat},
              );
      default:
        return context.tr('agents.triggers.summarySchedule', 'schedule');
    }
  }

  static Map<String, dynamic> _decodeSpec(String raw) {
    if (raw.trim().isEmpty) return <String, dynamic>{};
    try {
      final Object? decoded = jsonDecode(raw);
      return decoded is Map
          ? decoded.map(
              (Object? key, Object? value) => MapEntry('$key', value),
            )
          : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }
}

/// The create/edit form for one trigger, shown in an [AppDialog]. It pops a
/// [TriggerRequest] (or null on cancel). Every field is a shared-kit widget.
final class _TriggerEditorDialog extends StatefulWidget {
  const _TriggerEditorDialog({this.trigger});

  /// Null while creating a trigger.
  final TriggerInfo? trigger;

  @override
  State<_TriggerEditorDialog> createState() => _TriggerEditorDialogState();
}

final class _TriggerEditorDialogState extends State<_TriggerEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _prompt;

  // Schedule: interval / cron / at.
  late final TextEditingController _intervalSeconds;
  late final TextEditingController _cronExpr;
  late final TextEditingController _atIso;

  // Loop.
  late final TextEditingController _loopMaxIterations;
  late final TextEditingController _loopStopWhen;
  late final TextEditingController _loopCooldown;

  // External.
  late final TextEditingController _externalEvent;

  String _kind = 'schedule';
  String _scheduleMode = 'interval';
  String _atRepeat = 'none';
  bool _enabled = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final TriggerInfo? trigger = widget.trigger;
    final Map<String, dynamic> spec =
        _AgentTriggersSectionState._decodeSpec(trigger?.spec ?? '');
    _kind = trigger?.kind ?? 'schedule';
    _enabled = trigger?.enabled ?? true;
    _name = TextEditingController(text: trigger?.name ?? '');
    _prompt = TextEditingController(text: trigger?.prompt ?? '');

    _scheduleMode = _kind == 'schedule'
        ? (spec['mode'] as String? ?? 'interval')
        : 'interval';
    _intervalSeconds = TextEditingController(
      text: spec['mode'] == 'interval' && spec['seconds'] is num
          ? '${(spec['seconds'] as num).toInt()}'
          : '3600',
    );
    _cronExpr = TextEditingController(
      text: spec['mode'] == 'cron' ? (spec['expr'] as String? ?? '') : '',
    );
    _atIso = TextEditingController(
      text: spec['mode'] == 'at' ? (spec['iso'] as String? ?? '') : '',
    );
    _atRepeat = spec['mode'] == 'at'
        ? (spec['repeat'] as String? ?? 'none')
        : 'none';

    _loopMaxIterations = TextEditingController(
      text: _kind == 'loop' && spec['max_iterations'] is num
          ? '${(spec['max_iterations'] as num).toInt()}'
          : '',
    );
    _loopStopWhen = TextEditingController(
      text: _kind == 'loop' ? (spec['stop_when'] as String? ?? '') : '',
    );
    _loopCooldown = TextEditingController(
      text: _kind == 'loop' && spec['cooldown_seconds'] is num
          ? '${(spec['cooldown_seconds'] as num).toInt()}'
          : '0',
    );
    _externalEvent = TextEditingController(
      text: _kind == 'external' ? (spec['event'] as String? ?? '') : '',
    );
  }

  @override
  void dispose() {
    for (final TextEditingController controller in <TextEditingController>[
      _name,
      _prompt,
      _intervalSeconds,
      _cronExpr,
      _atIso,
      _loopMaxIterations,
      _loopStopWhen,
      _loopCooldown,
      _externalEvent,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  /// Serializes the kind-specific fields to the JSON the engine expects, or
  /// sets [_error] and returns null when a field is invalid.
  String? _spec() {
    switch (_kind) {
      case 'schedule':
        switch (_scheduleMode) {
          case 'interval':
            final int? seconds = int.tryParse(_intervalSeconds.text.trim());
            if (seconds == null || seconds <= 0) {
              _error = context.tr(
                'agents.triggers.errInterval',
                'Enter the interval in whole seconds.',
              );
              return null;
            }
            return jsonEncode(<String, dynamic>{
              'mode': 'interval',
              'seconds': seconds,
            });
          case 'cron':
            final String expr = _cronExpr.text.trim();
            if (expr.isEmpty) {
              _error = context.tr(
                'agents.triggers.errCron',
                'Enter a cron expression (m h dom mon dow).',
              );
              return null;
            }
            return jsonEncode(<String, dynamic>{'mode': 'cron', 'expr': expr});
          case 'at':
            final String iso = _atIso.text.trim();
            if (DateTime.tryParse(iso) == null) {
              _error = context.tr(
                'agents.triggers.errIso',
                'Enter a valid ISO 8601 date and time.',
              );
              return null;
            }
            return jsonEncode(<String, dynamic>{
              'mode': 'at',
              'iso': iso,
              'repeat': _atRepeat,
            });
          default:
            _error = context.tr(
              'agents.triggers.errMode',
              'Choose a schedule mode.',
            );
            return null;
        }
      case 'loop':
        final String rawMax = _loopMaxIterations.text.trim();
        final int? maxIterations = rawMax.isEmpty
            ? null
            : int.tryParse(rawMax);
        if (rawMax.isNotEmpty && (maxIterations == null || maxIterations <= 0)) {
          _error = context.tr(
            'agents.triggers.errMaxIterations',
            'Max iterations must be a whole number, or leave it empty.',
          );
          return null;
        }
        final int cooldown = int.tryParse(_loopCooldown.text.trim()) ?? 0;
        return jsonEncode(<String, dynamic>{
          'max_iterations': maxIterations,
          'stop_when': _loopStopWhen.text.trim(),
          'cooldown_seconds': cooldown,
        });
      case 'external':
        final String event = _externalEvent.text.trim();
        return jsonEncode(
          event.isEmpty ? <String, dynamic>{} : <String, dynamic>{'event': event},
        );
      default:
        return jsonEncode(<String, dynamic>{});
    }
  }

  void _submit() {
    final String prompt = _prompt.text.trim();
    if (prompt.isEmpty) {
      setState(
        () => _error = context.tr(
          'agents.triggers.errPrompt',
          'Enter the prompt the trigger runs.',
        ),
      );
      return;
    }
    _error = null;
    final String? spec = _spec();
    if (spec == null) {
      setState(() {});
      return;
    }
    final String name = _name.text.trim();
    Navigator.of(context).pop(
      TriggerRequest(
        name: name.isEmpty ? null : name,
        kind: _kind,
        spec: spec,
        prompt: prompt,
        enabled: _enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AppDialog(
    title: widget.trigger == null
        ? context.tr('agents.triggers.add', 'Add trigger')
        : context.tr('agents.triggers.edit', 'Edit trigger'),
    width: 420,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AppTextField(
          label: context.tr('agents.triggers.name', 'Name'),
          controller: _name,
          hintText: context.tr('agents.triggers.nameHint', 'Optional name'),
          textInputAction: TextInputAction.next,
        ),
        AppFieldLabel(context.tr('agents.triggers.kind', 'Kind')),
        AppDropdownField<String>(
          value: _kind,
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'schedule',
              child: Text(
                context.tr('agents.triggers.kindSchedule', 'Schedule'),
              ),
            ),
            DropdownMenuItem<String>(
              value: 'loop',
              child: Text(context.tr('agents.triggers.kindLoop', 'Loop')),
            ),
            DropdownMenuItem<String>(
              value: 'external',
              child: Text(
                context.tr('agents.triggers.kindExternal', 'External event'),
              ),
            ),
          ],
          onChanged: (String? value) {
            if (value == null) return;
            setState(() {
              _kind = value;
              _error = null;
            });
          },
        ),
        ..._buildKindFields(),
        AppTextField(
          label: context.tr('agents.triggers.prompt', 'Prompt'),
          controller: _prompt,
          minLines: 3,
          maxLines: 8,
          hintText: context.tr(
            'agents.triggers.promptHint',
            'What the agent should do when this trigger fires',
          ),
        ),
        const SizedBox(height: 8),
        AppSwitchTile(
          title: context.tr('agents.triggers.enabled', 'Enabled'),
          value: _enabled,
          onChanged: (bool value) => setState(() => _enabled = value),
        ),
        if (_error case final String error) AppFormError(error: error),
      ],
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.tr('agents.triggers.cancel', 'Cancel')),
      ),
      FilledButton(
        onPressed: _submit,
        child: Text(
          widget.trigger == null
              ? context.tr('agents.triggers.addShort', 'Add')
              : context.tr('agents.triggers.save', 'Save'),
        ),
      ),
    ],
  );

  List<Widget> _buildKindFields() => switch (_kind) {
    'schedule' => <Widget>[
      AppFieldLabel(context.tr('agents.triggers.mode', 'Mode')),
      AppDropdownField<String>(
        value: _scheduleMode,
        items: <DropdownMenuItem<String>>[
          DropdownMenuItem<String>(
            value: 'interval',
            child: Text(context.tr('agents.triggers.modeInterval', 'Interval')),
          ),
          DropdownMenuItem<String>(
            value: 'cron',
            child: Text(context.tr('agents.triggers.modeCron', 'Cron')),
          ),
          DropdownMenuItem<String>(
            value: 'at',
            child: Text(context.tr('agents.triggers.modeAt', 'At a time')),
          ),
        ],
        onChanged: (String? value) {
          if (value == null) return;
          setState(() {
            _scheduleMode = value;
            _error = null;
          });
        },
      ),
      ...switch (_scheduleMode) {
        'interval' => <Widget>[
          AppTextField(
            label: context.tr('agents.triggers.everySeconds', 'Every (seconds)'),
            controller: _intervalSeconds,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.digitsOnly,
            ],
            hintText: '3600',
          ),
        ],
        'cron' => <Widget>[
          AppTextField(
            label: context.tr('agents.triggers.cronExpr', 'Cron expression'),
            controller: _cronExpr,
            hintText: 'm h dom mon dow',
          ),
        ],
        'at' => <Widget>[
          AppTextField(
            label: context.tr('agents.triggers.atIso', 'At (ISO 8601)'),
            controller: _atIso,
            hintText: '2025-01-31T09:00:00Z',
          ),
          AppFieldLabel(context.tr('agents.triggers.repeat', 'Repeat')),
          AppDropdownField<String>(
            value: _atRepeat,
            items: <DropdownMenuItem<String>>[
              DropdownMenuItem<String>(
                value: 'none',
                child: Text(context.tr('agents.triggers.repeatNone', 'None')),
              ),
              DropdownMenuItem<String>(
                value: 'daily',
                child: Text(context.tr('agents.triggers.repeatDaily', 'Daily')),
              ),
              DropdownMenuItem<String>(
                value: 'weekly',
                child: Text(
                  context.tr('agents.triggers.repeatWeekly', 'Weekly'),
                ),
              ),
            ],
            onChanged: (String? value) {
              if (value == null) return;
              setState(() => _atRepeat = value);
            },
          ),
        ],
        _ => <Widget>[],
      },
    ],
    'loop' => <Widget>[
      AppTextField(
        label: context.tr(
          'agents.triggers.maxIterations',
          'Max iterations (optional)',
        ),
        controller: _loopMaxIterations,
        keyboardType: TextInputType.number,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        hintText: context.tr(
          'agents.triggers.maxIterationsHint',
          'Leave empty for no limit',
        ),
      ),
      AppTextField(
        label: context.tr('agents.triggers.stopWhen', 'Stop when'),
        controller: _loopStopWhen,
        minLines: 2,
        maxLines: 4,
        hintText: context.tr(
          'agents.triggers.stopWhenHint',
          'Describe when the loop should stop',
        ),
      ),
      AppTextField(
        label: context.tr(
          'agents.triggers.cooldown',
          'Cooldown (seconds)',
        ),
        controller: _loopCooldown,
        keyboardType: TextInputType.number,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        hintText: '0',
      ),
    ],
    'external' => <Widget>[
      AppTextField(
        label: context.tr('agents.triggers.eventName', 'Event name'),
        controller: _externalEvent,
        hintText: context.tr(
          'agents.triggers.eventNameHint',
          'Optional event name',
        ),
      ),
    ],
    _ => <Widget>[],
  };
}

