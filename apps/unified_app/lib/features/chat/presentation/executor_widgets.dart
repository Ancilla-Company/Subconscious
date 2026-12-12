import 'package:core_business_logic/core_business_logic.dart' as core;
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../hive/executor_selection.dart';
import '../engine_llm_provider.dart';

const String _homeValue = '';

/// Human readable task state for the status line.
String taskStatusLabel(BuildContext context, core.TaskStatus status) =>
    switch (status) {
      core.TaskStatus.queued => context.tr('chat.task.queued', 'Queued'),
      core.TaskStatus.running => context.tr('chat.task.running', 'Running'),
      core.TaskStatus.waitingApproval => context.tr(
        'chat.task.waitingApproval',
        'Waiting for approval',
      ),
      core.TaskStatus.done => context.tr('chat.task.done', 'Done'),
      core.TaskStatus.failed => context.tr('chat.task.failed', 'Failed'),
      core.TaskStatus.cancelled => context.tr(
        'chat.task.cancelled',
        'Cancelled',
      ),
      core.TaskStatus.interrupted => context.tr(
        'chat.task.interrupted',
        'Interrupted',
      ),
      core.TaskStatus.unknown => context.tr('chat.task.unknown', 'Unknown'),
    };

/// Composer controls for where work happens.
///
/// * Run on: choose which engine node runs the next message of this thread.
///   Lists this node's engine (default) plus other active, verified, online full
///   nodes. The choice is stored per thread on this device only. Hidden when
///   there is nothing to choose.
/// * Connected clients: the clients an agent can act through on its own (the
///   browser extension, the phone, ...). The agent picks one by using its tools,
///   so nothing here is selectable; the list only shows what is available.
///   Hidden when no connected client has registered tools.
final class ExecutorPicker extends StatelessWidget {
  const ExecutorPicker({
    required this.provider,
    required this.directory,
    required this.onSelected,
    this.enabled = true,
    this.size = AppIconButtonSize.compact,
    this.minTouchTarget,
    super.key,
  });

  /// Size of the trigger, matching the other composer controls.
  final AppIconButtonSize size;
  final double? minTouchTarget;

  final EngineLlmProvider provider;
  final ExecutorDirectory directory;

  /// Called with the chosen target, or null for the connected engine (home).
  final ValueChanged<ExecutorOption?> onSelected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[provider, directory]),
      builder: (BuildContext context, Widget? _) {
        final List<ExecutorOption> options = directory.options;
        final String? selected = provider.executorNodeId;
        final bool showNodes = options.length > 1 || selected != null;
        final List<ConnectedClient> clients = directory.actingClients;
        if (!showNodes && clients.isEmpty) return const SizedBox.shrink();
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showNodes) _nodePicker(context, options, selected),
            if (clients.isNotEmpty)
              ConnectedClientsButton(
                clients: clients,
                size: size,
                minTouchTarget: minTouchTarget,
              ),
          ],
        );
      },
    );
  }

  Widget _nodePicker(
    BuildContext context,
    List<ExecutorOption> options,
    String? selected,
  ) {
    final String selectedKey = selected ?? _homeValue;
    final bool known =
        selected == null ||
        options.any((ExecutorOption o) => o.selectionKey == selectedKey);
    final String selectedName = selected == null
        ? options.first.name
        : (directory.nameOf(selected) ?? selected);
    final Map<String, ExecutorOption> byKey = <String, ExecutorOption>{
      for (final ExecutorOption option in options) option.selectionKey: option,
    };
    // The picker carries its own trailing gap, so the composer row has no
    // extra gap when it is hidden (SizedBox.shrink above).
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.control),
      child: AppPopupMenu<String>(
        key: const ValueKey<String>('executor-picker'),
        tooltip: context.tr(
          'chat.executor.runOnTooltip',
          'Run on: {name}',
          args: <String, Object?>{'name': selectedName},
        ),
        sheetTitle: context.tr('chat.executor.runOn', 'Run on'),
        sheetBreakpoint: 600,
        enabled: enabled && (options.length > 1 || selected != null),
        size: size,
        minTouchTarget: minTouchTarget,
        iconSize: 19,
        icon: selected == null
            ? FluentIcons.laptop_20_regular
            : FluentIcons.phone_laptop_20_regular,
        onSelected: (String value) =>
            onSelected(value == _homeValue ? null : byKey[value]),
        items: <AppMenuItem<String>>[
          for (final ExecutorOption option in options)
            _item(option, option.selectionKey == selectedKey),
          if (!known)
            _item(
              ExecutorOption(
                nodeId: selected,
                name: context.tr(
                  'chat.executor.offlineName',
                  '{name} (offline)',
                  args: <String, Object?>{
                    'name': directory.nameOf(selected) ?? selected,
                  },
                ),
              ),
              true,
            ),
        ],
      ),
    );
  }

  AppMenuItem<String> _item(ExecutorOption option, bool selected) =>
      AppMenuItem<String>(
        key: ValueKey<String>(
          'executor-${option.isHome ? 'home' : option.selectionKey}',
        ),
        value: option.selectionKey,
        label: option.name,
        subtitle: option.subtitle.isEmpty ? null : option.subtitle,
        checked: selected,
      );
}

/// Lists the connected clients an agent can act through right now, with what it
/// can do on each. Informational only: the agent chooses where to act by using
/// the tools a client registered, so there is nothing to select.
final class ConnectedClientsButton extends StatelessWidget {
  const ConnectedClientsButton({
    required this.clients,
    this.size = AppIconButtonSize.compact,
    this.minTouchTarget,
    super.key,
  });

  final List<ConnectedClient> clients;
  final AppIconButtonSize size;
  final double? minTouchTarget;

  static IconData _iconFor(String? type) => switch (type) {
    'browser_extension' => FluentIcons.globe_20_regular,
    'mobile' => FluentIcons.phone_20_regular,
    'desktop' => FluentIcons.desktop_20_regular,
    _ => FluentIcons.plug_connected_20_regular,
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.control),
      child: AppPopupMenu<String>(
        key: const ValueKey<String>('connected-clients'),
        tooltip: clients.length == 1
            ? context.tr(
                'chat.executor.clientsOne',
                'The agent can act through {name}',
                args: <String, Object?>{'name': clients.single.name},
              )
            : context.tr(
                'chat.executor.clientsMany',
                'The agent can act through {n} connected clients',
                args: <String, Object?>{'n': clients.length},
              ),
        sheetTitle: context.tr(
          'chat.executor.clientsTitle',
          'The agent can act through',
        ),
        sheetBreakpoint: 600,
        size: size,
        minTouchTarget: minTouchTarget,
        iconSize: 19,
        icon: FluentIcons.plug_connected_20_regular,
        // Rows are informational: picking one does nothing.
        onSelected: (String _) {},
        items: <AppMenuItem<String>>[
          for (final ConnectedClient client in clients)
            AppMenuItem<String>(
              key: ValueKey<String>('connected-client-${client.id}'),
              value: client.id,
              label: client.name,
              subtitle: client.toolsLabel,
              icon: _iconFor(client.type),
            ),
        ],
      ),
    );
  }
}

/// Task line above the composer: state, node name and a cancel button.
final class TaskStatusBar extends StatelessWidget {
  const TaskStatusBar({required this.provider, super.key});

  final EngineLlmProvider provider;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: provider,
      builder: (BuildContext context, Widget? _) {
        final core.TaskStatus? status = provider.taskStatus;
        final String? node = provider.ranOnLabel;
        if (status == null && node == null) return const SizedBox.shrink();
        final ColorScheme colors = Theme.of(context).colorScheme;
        final bool failed =
            status == core.TaskStatus.failed ||
            status == core.TaskStatus.interrupted;
        final String statusText = status == null
            ? context.tr(
                'chat.task.lastRanOn',
                'Last task ran on {node}',
                args: <String, Object?>{'node': node},
              )
            : node == null
            ? taskStatusLabel(context, status)
            : context.tr(
                'chat.task.statusOn',
                '{status} on {node}',
                args: <String, Object?>{
                  'status': taskStatusLabel(context, status),
                  'node': node,
                },
              );
        final String text = failed && provider.taskError != null
            ? context.tr(
                'chat.task.withError',
                '{text}: {error}',
                args: <String, Object?>{
                  'text': statusText,
                  'error': provider.taskError,
                },
              )
            : statusText;
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 2, 6, 2),
          child: Row(
            children: <Widget>[
              if (provider.hasActiveTask)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox.square(
                    dimension: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              Expanded(
                child: Text(
                  text,
                  key: const ValueKey<String>('task-status'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: failed ? colors.error : colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (provider.hasActiveTask)
                TextButton(
                  key: const ValueKey<String>('task-cancel'),
                  onPressed: provider.cancelActiveTask,
                  child: Text(context.tr('chat.task.cancel', 'Cancel')),

                ),
            ],
          ),
        );
      },
    );
  }
}

/// Small "ran on" tag with the node name for assistant messages.
final class NodeBadge extends StatelessWidget {
  const NodeBadge({required this.name, super.key});
  final String name;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(left: 6), child: AppBadge(name));
}
