import 'dart:async';
import 'dart:convert';
import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import '../../dashboard/controller/dashboard_controller.dart';

const double _nodeWidth = 220;
const double _nodeHeight = 96;

String _describe(Object error) =>
    error is StateError ? error.message.toString() : '$error';

String _pretty(Object? json) => const JsonEncoder.withIndent('  ').convert(json);

/// The workflow of one saved agent: the steps that guide it through its job,
/// drawn as a diagram on the shared whiteboard, with a details panel for the
/// selected step and a validated editor. An agent with no workflow of its own
/// shows (and runs) the engine's default one.
///
/// The assistant can also change the workflow through its agent tools; the
/// diagram reloads when the saved agent changes.
final class AgentWorkflowSection extends StatefulWidget {
  const AgentWorkflowSection({
    required this.rest,
    required this.saveAgent,
    required this.agent,
    super.key,
  });

  /// The engine's REST client right now (null while disconnected).
  final RestEngineClient? Function() rest;

  /// Saves a full agent update and returns the stored agent.
  final Future<AgentInfo> Function(AgentInfo agent, AgentRequest request)
  saveAgent;
  final AgentInfo agent;

  @override
  State<AgentWorkflowSection> createState() => _AgentWorkflowSectionState();
}

final class _AgentWorkflowSectionState extends State<AgentWorkflowSection> {
  AgentGraphView? _view;
  bool _isLoading = true;
  bool _isBusy = false;
  Object? _error;
  String? _selectedId;
  int _loadVersion = 0;

  RestEngineClient? get _rest => widget.rest();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant AgentWorkflowSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agent.uuid != widget.agent.uuid) _selectedId = null;
    // Saved here, by the assistant's tools, or on another device.
    if (oldWidget.agent.uuid != widget.agent.uuid ||
        oldWidget.agent.graphConfig != widget.agent.graphConfig) {
      unawaited(_load());
    }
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
              'agents.workflow.engineNotConnected',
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
      final AgentGraphView view = await rest
          .getAgentGraph(widget.agent.uuid)
          .timeout(DashboardController.requestTimeout);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _view = view;
        _isLoading = false;
        if (view.graph.node(_selectedId ?? '') == null) _selectedId = null;
      });
    } on Object catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _apply(AgentRequest request) async {
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await widget.saveAgent(widget.agent, request);
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _edit() async {
    final RestEngineClient? rest = _rest;
    if (rest == null || _isBusy) return;
    final String initial;
    try {
      final String? current = widget.agent.graphConfig;
      initial = current != null
          ? _pretty(jsonDecode(current))
          : _pretty(
              await rest.getAgentGraphTemplate().timeout(
                DashboardController.requestTimeout,
              ),
            );
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
      return;
    }
    if (!mounted) return;
    final String? saved = await showAppDialog<String>(
      context: context,
      builder: (BuildContext context) =>
          _GraphEditorDialog(rest: rest, initial: initial),
    );
    if (saved == null || !mounted) return;
    await _apply(widget.agent.toRequest(graphConfig: saved));
  }

  Future<void> _useDefault() async {
    if (_isBusy) return;
    final bool confirmed = await showAppConfirmDialog(
      context: context,
      title: context.tr(
        'agents.workflow.useDefaultTitle',
        'Use the default workflow?',
      ),
      message: context.tr(
        'agents.workflow.useDefaultMessage',
        'This removes the workflow of “{name}”. '
            'It will use the default workflow again.',
        args: <String, Object?>{'name': widget.agent.name},
      ),
      confirmLabel: context.tr('agents.workflow.useDefault', 'Use default'),
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _apply(widget.agent.toRequest(clearGraph: true));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AgentGraphView? view = _view;
    final AgentGraphNode? selected = _selectedId == null
        ? null
        : view?.graph.node(_selectedId!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_isLoading && view == null)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else if (view != null) ...<Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              AppBadge(
                view.isCustom
                    ? context.tr(
                        'agents.workflow.customBadge',
                        'Custom workflow',
                      )
                    : context.tr(
                        'agents.workflow.defaultBadge',
                        'Default workflow',
                      ),
                tone: view.isCustom ? AppBadgeTone.accent : AppBadgeTone.neutral,
                icon: FluentIcons.bot_20_regular,
              ),
              AppBadge(
                context.tr(
                  'agents.workflow.stepCount',
                  '{count} steps',
                  args: <String, Object?>{'count': view.graph.nodes.length},
                ),
              ),
              AppBadge(
                context.tr(
                  'agents.workflow.maxMoves',
                  'up to {count} moves per run',
                  args: <String, Object?>{'count': view.graph.maxSteps},
                ),
              ),
            ],
          ),
          if (view.graph.description.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              view.graph.description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (view.error case final String problem)
            AppFormError(
              error: context.tr(
                'agents.workflow.notValid',
                'This workflow is not valid: {problem}',
                args: <String, Object?>{'problem': problem},
              ),
            ),
          const SizedBox(height: 10),
          if (view.graph.nodes.isEmpty)
            AppEmptyMessage(
              context.tr(
                'agents.workflow.noSteps',
                'This workflow has no steps.',
              ),
            )
          else
            _GraphBoard(
              graph: view.graph,
              selectedId: _selectedId,
              onSelect: (String id) => setState(
                () => _selectedId = _selectedId == id ? null : id,
              ),
            ),
          if (selected != null) ...<Widget>[
            const SizedBox(height: 10),
            _NodeDetails(graph: view.graph, node: selected),
          ],
        ],
        if (_error case final Object error)
          AppFormError(
            error: context.tr(
              'agents.workflow.operationFailed',
              'Workflow operation failed: {error}',
              args: <String, Object?>{'error': _describe(error)},
            ),
          ),
        const SizedBox(height: 8),
        AppButtonRow(
          children: <Widget>[
            if (view?.isCustom ?? false)
              OutlinedButton(
                onPressed: _isBusy ? null : () => unawaited(_useDefault()),
                child: Text(
                  context.tr('agents.workflow.useDefault', 'Use default'),
                ),
              ),
            FilledButton.icon(
              onPressed: _isBusy ? null : () => unawaited(_edit()),
              icon: const Icon(FluentIcons.edit_20_regular, size: 18),
              label: Text(
                view?.isCustom ?? false
                    ? context.tr('agents.workflow.edit', 'Edit workflow')
                    : context.tr(
                        'agents.workflow.customise',
                        'Customise workflow',
                      ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The diagram: one card per step on the shared whiteboard, with arrows for the
/// transitions. Loops arc over the top; the fallback among several conditions
/// is dashed.
final class _GraphBoard extends StatelessWidget {
  const _GraphBoard({
    required this.graph,
    required this.selectedId,
    required this.onSelect,
  });

  final AgentGraph graph;
  final String? selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final AgentGraphLayout layout = AgentGraphLayout.of(
      graph,
      nodeWidth: _nodeWidth,
      nodeHeight: _nodeHeight,
    );
    final bool hasLoop = layout.edges.any(
      (AgentGraphEdgeLayout edge) => edge.isBack,
    );
    // Loops arc above the top row, so leave room for them when framing.
    final Rect bounds = Rect.fromLTRB(
      0,
      hasLoop ? -80 : 0,
      layout.width,
      layout.height,
    );
    return Container(
      height: 340,
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: AppRadii.standard,
      ),
      clipBehavior: Clip.antiAlias,
      child: AppWhiteboard(
        minScale: 0.3,
        maxScale: 2,
        fit: bounds,
        edges: <AppWhiteboardEdge>[
          for (final AgentGraphEdgeLayout edge in layout.edges)
            AppWhiteboardEdge(
              from: Offset(edge.from.x, edge.from.y),
              to: Offset(edge.to.x, edge.to.y),
              label: edge.label,
              loop: edge.isBack,
              dashed: edge.isDefault,
              color: selectedId != null &&
                      (edge.fromId == selectedId || edge.toId == selectedId)
                  ? colors.primary
                  : null,
            ),
        ],
        children: <AppWhiteboardNode>[
          for (final AgentGraphNode node in graph.nodes)
            if (layout.positions[node.id] case final position?)
              AppWhiteboardNode(
                offset: Offset(position.x, position.y),
                child: _NodeCard(
                  node: node,
                  isEntry: node.id == graph.entryNode,
                  isSelected: node.id == selectedId,
                  onTap: () => onSelect(node.id),
                ),
              ),
        ],
      ),
    );
  }
}

/// How each kind of step looks on the diagram.
({IconData icon, Color background, Color foreground, String label}) _nodeStyle(
  BuildContext context,
  ColorScheme colors,
  AgentGraphNode node,
) => switch (node.type) {
  'llm' => (
    icon: FluentIcons.bot_20_regular,
    background: colors.primaryContainer,
    foreground: colors.onPrimaryContainer,
    label: node.stream
        ? context.tr('agents.workflow.nodeModelAnswers', 'Model · answers')
        : context.tr('agents.workflow.nodeModelInternal', 'Model · internal'),
  ),
  'tool' => (
    icon: FluentIcons.flash_20_regular,
    background: colors.tertiaryContainer,
    foreground: colors.onTertiaryContainer,
    label: context.tr('agents.workflow.nodeTool', 'Tool'),
  ),
  'condition' => (
    icon: Icons.alt_route,
    background: colors.secondaryContainer,
    foreground: colors.onSecondaryContainer,
    label: context.tr('agents.workflow.nodeDecision', 'Decision'),
  ),
  _ => (
    icon: Icons.flag_outlined,
    background: colors.surfaceContainerHighest,
    foreground: colors.onSurface,
    label: context.tr('agents.workflow.nodeFinish', 'Finish'),
  ),
};

/// What a card says about a step, in a line or two.
String _nodeSummary(BuildContext context, AgentGraphNode node) {
  switch (node.type) {
    case 'llm':
      final String prompt = (node.prompt ?? '').trim().replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      return prompt.isEmpty
          ? context.tr('agents.workflow.noPrompt', 'No prompt')
          : prompt;
    case 'tool':
      return context.tr(
        'agents.workflow.callsTool',
        'Calls {tool}',
        args: <String, Object?>{
          'tool':
              node.tool ??
              context.tr('agents.workflow.aTool', 'a tool'),
        },
      );
    case 'condition':
      return context.tr(
        'agents.workflow.choosesNext',
        'Chooses the next step',
      );
    default:
      return context.tr('agents.workflow.runEnds', 'The run ends here');
  }
}

final class _NodeCard extends StatelessWidget {
  const _NodeCard({
    required this.node,
    required this.isEntry,
    required this.isSelected,
    required this.onTap,
  });

  final AgentGraphNode node;
  final bool isEntry;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final style = _nodeStyle(context, colors, node);
    return Semantics(
      button: true,
      selected: isSelected,
      label: context.tr(
        'agents.workflow.nodeSemantics',
        '{kind} step {id}',
        args: <String, Object?>{'kind': style.label, 'id': node.id},
      ),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: _nodeWidth,
          height: _nodeHeight,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: style.background,
            borderRadius: AppRadii.standard,
            border: Border.all(
              color: isSelected ? colors.primary : colors.outlineVariant,
              width: isSelected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(style.icon, size: 16, color: style.foreground),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      node.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: style.foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (isEntry)
                    Text(
                      context.tr('agents.workflow.startCaps', 'START'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: style.foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  _nodeSummary(context, node),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: style.foreground,
                  ),
                ),
              ),
              Text(
                style.label,
                maxLines: 1,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: style.foreground.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The selected step in full: its prompt or tool, what it saves, and where it
/// can go next.
final class _NodeDetails extends StatelessWidget {
  const _NodeDetails({required this.graph, required this.node});

  final AgentGraph graph;
  final AgentGraphNode node;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final style = _nodeStyle(context, colors, node);
    final TextStyle? muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: AppRadii.standard,
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(style.icon, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${node.id} · ${style.label}',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              if (node.id == graph.entryNode)
                AppBadge(context.tr('agents.workflow.start', 'Start')),
            ],
          ),
          if (node.type == 'llm') ...<Widget>[
            const SizedBox(height: 8),
            Text(
              context.tr('agents.workflow.prompt', 'Prompt'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                child: SelectableText(
                  (node.prompt ?? '').trim().isEmpty ? '—' : node.prompt!,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ),
            if (node.tools.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                context.tr('agents.workflow.tools', 'Tools'),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final String tool in node.tools) AppBadge(tool),
                ],
              ),
            ],
            if (node.outputState != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'agents.workflow.savesAnswer',
                  'Saves its answer as “{name}” for later steps.',
                  args: <String, Object?>{'name': node.outputState},
                ),
                style: muted,
              ),
            ],
          ],
          if (node.type == 'tool') ...<Widget>[
            const SizedBox(height: 8),
            Text(
              context.tr(
                'agents.workflow.callsTool',
                'Calls {tool}',
                args: <String, Object?>{'tool': node.tool ?? '—'},
              ),
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (node.transitions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              context.tr('agents.workflow.then', 'Then'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            for (final AgentGraphTransition transition in node.transitions)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  transition.condition == null
                      ? '→ ${transition.target}'
                            '${node.transitions.length > 1 ? '  ${context.tr('agents.workflow.otherwise', '(otherwise)')}' : ''}'
                      : context.tr(
                          'agents.workflow.transitionWhen',
                          '→ {target}  when {condition}',
                          args: <String, Object?>{
                            'target': transition.target,
                            'condition': transition.condition!.label,
                          },
                        ),
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// The JSON editor for a workflow. It pops the checked graph as JSON text, or
/// null on cancel. The engine does the checking (the same rules that apply when
/// the assistant edits a workflow), so what saves is always runnable.
final class _GraphEditorDialog extends StatefulWidget {
  const _GraphEditorDialog({required this.rest, required this.initial});

  final RestEngineClient rest;
  final String initial;

  @override
  State<_GraphEditorDialog> createState() => _GraphEditorDialogState();
}

final class _GraphEditorDialogState extends State<_GraphEditorDialog> {
  late final TextEditingController _text;
  AgentGraphCheck? _result;
  Object? _problem;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _check({required bool thenSave}) async {
    setState(() {
      _isBusy = true;
      _result = null;
      _problem = null;
    });
    try {
      final AgentGraphCheck result = await widget.rest
          .validateAgentGraph(_text.text)
          .timeout(DashboardController.requestTimeout);
      if (!mounted) return;
      if (result.ok && thenSave && result.graph != null) {
        Navigator.pop(context, jsonEncode(result.graph));
        return;
      }
      setState(() => _result = result);
    } on Object catch (error) {
      if (mounted) setState(() => _problem = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _useTemplate() async {
    setState(() {
      _isBusy = true;
      _result = null;
      _problem = null;
    });
    try {
      final Map<String, dynamic> template = await widget.rest
          .getAgentGraphTemplate()
          .timeout(DashboardController.requestTimeout);
      if (mounted) _text.text = _pretty(template);
    } on Object catch (error) {
      if (mounted) setState(() => _problem = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AgentGraphCheck? result = _result;
    return AppDialog(
      title: context.tr('agents.workflow.edit', 'Edit workflow'),
      width: 680,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            context.tr(
              'agents.workflow.editorHelp',
              'Steps are nodes (model, tool, decision, end). Each node lists '
                  'where it can go next; the first transition whose condition holds '
                  'is taken. Check validates it before saving.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          AppTextField(
            controller: _text,
            minLines: 14,
            maxLines: 22,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.multiline,
          ),
          if (result != null && result.ok) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              context.tr('agents.workflow.valid', 'This workflow is valid.'),
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            if (result.outline != null)
              SelectableText(result.outline!, style: theme.textTheme.bodySmall),
          ],
          if (result != null && !result.ok)
            AppFormError(
              error:
                  result.error ??
                  context.tr(
                    'agents.workflow.invalid',
                    'The workflow is not valid.',
                  ),
            ),
          if (_problem case final Object error)
            AppFormError(
              error: context.tr(
                'agents.workflow.checkFailed',
                'Could not check: {error}',
                args: <String, Object?>{'error': _describe(error)},
              ),
            ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _isBusy ? null : () => Navigator.pop(context),
          child: Text(context.tr('agents.workflow.cancel', 'Cancel')),
        ),
        OutlinedButton(
          onPressed: _isBusy ? null : () => unawaited(_useTemplate()),
          child: Text(
            context.tr('agents.workflow.fromTemplate', 'Start from template'),
          ),
        ),
        OutlinedButton(
          onPressed: _isBusy ? null : () => unawaited(_check(thenSave: false)),
          child: Text(context.tr('agents.workflow.check', 'Check')),
        ),
        FilledButton(
          onPressed: _isBusy ? null : () => unawaited(_check(thenSave: true)),
          child: Text(context.tr('agents.workflow.save', 'Save')),
        ),
      ],
    );
  }
}

/// Which skills one saved agent works with. Off means it uses the workspace's
/// skills; on lets you pick the ones it needs. Changes save immediately.
final class AgentSkillsSection extends StatefulWidget {
  const AgentSkillsSection({
    required this.rest,
    required this.saveAgent,
    required this.agent,
    super.key,
  });

  /// The engine's REST client right now (null while disconnected).
  final RestEngineClient? Function() rest;

  /// Saves a full agent update and returns the stored agent.
  final Future<AgentInfo> Function(AgentInfo agent, AgentRequest request)
  saveAgent;
  final AgentInfo agent;

  @override
  State<AgentSkillsSection> createState() => _AgentSkillsSectionState();
}

final class _AgentSkillsSectionState extends State<AgentSkillsSection> {
  List<SkillEntry> _skills = const <SkillEntry>[];
  bool _isLoading = true;
  bool _isBusy = false;
  Object? _error;

  /// Whether the picker is open. The engine treats "none picked" the same as
  /// "inherit", so this is what keeps the list on screen while you pick.
  late bool _isPicking = widget.agent.skills != null;
  int _loadVersion = 0;

  RestEngineClient? get _rest => widget.rest();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant AgentSkillsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agent.uuid != widget.agent.uuid) {
      _isPicking = widget.agent.skills != null;
      unawaited(_load());
    }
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
              'agents.skills.engineNotConnected',
              'The Subconscious engine is not connected.',
            ),
          );
        });
      }
      return;
    }
    try {
      final List<SkillEntry> loaded = await rest.listSkills().timeout(
        DashboardController.requestTimeout,
      );
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _skills = <SkillEntry>[
          for (final SkillEntry skill in loaded)
            if (skill.enabled && skill.valid) skill,
        ];
        _isLoading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _save(List<String>? names) async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await widget.saveAgent(
        widget.agent,
        names == null || names.isEmpty
            ? widget.agent.toRequest(clearSkills: true)
            : widget.agent.toRequest(skillsConfig: jsonEncode(names)),
      );
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  bool _isPicked(SkillEntry skill) => (widget.agent.skills ?? const <String>[])
      .any((String name) => name.toLowerCase() == skill.name.toLowerCase());

  void _toggle(SkillEntry skill, bool picked) {
    final List<String> names = <String>[
      for (final String name in widget.agent.skills ?? const <String>[])
        if (name.toLowerCase() != skill.name.toLowerCase()) name,
      if (picked) skill.name,
    ];
    unawaited(_save(names));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppSwitchTile(
          title: context.tr(
            'agents.skills.choose',
            'Choose skills for this agent',
          ),
          subtitle: _isPicking
              ? context.tr(
                  'agents.skills.pickHelp',
                  "Pick the skills it works with. With none picked it uses the workspace's.",
                )
              : context.tr(
                  'agents.skills.usesWorkspace',
                  "It uses the workspace's skills.",
                ),
          value: _isPicking,
          onChanged: _isBusy
              ? null
              : (bool value) {
                  setState(() => _isPicking = value);
                  if (!value) unawaited(_save(null));
                },
        ),
        if (_isPicking) ...<Widget>[
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (_skills.isEmpty)
            AppEmptyMessage(
              context.tr('agents.skills.none', 'No skills are set up yet.'),
            )
          else
            for (final SkillEntry skill in _skills)
              AppSwitchTile(
                title: skill.alias?.trim().isNotEmpty ?? false
                    ? skill.alias!
                    : skill.name,
                subtitle: skill.description,
                value: _isPicked(skill),
                onChanged: _isBusy
                    ? null
                    : (bool value) => _toggle(skill, value),
              ),
        ],
        if (_error case final Object error)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: AppFormError(
              error: context.tr(
                'agents.skills.operationFailed',
                'Skills operation failed: {error}',
                args: <String, Object?>{'error': _describe(error)},
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Divider(height: 1, color: theme.colorScheme.outlineVariant),
        ),
      ],
    );
  }
}
