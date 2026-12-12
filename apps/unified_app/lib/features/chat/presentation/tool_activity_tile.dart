import 'dart:async';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart' as core;
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../editor/controller/text_file_types.dart';
import '../../editor/presentation/recorded_changes_view.dart';

/// One tool call in the chat history: what was called, whether the user
/// approved it, how it ended, and for a sub-agent what it did. Collapsed until
/// opened. Built from the kit's [AppActivityCard].
final class ToolActivityTile extends StatelessWidget {
  const ToolActivityTile({required this.call, this.onShowChanges, super.key});

  final core.ToolCallInfo call;

  /// Opens the edited file in the editor and shows [core.FileChange] over it.
  /// Returns false when the file cannot be opened there (deleted, outside the
  /// workspace); the tile then shows the change in a dialog. Null always
  /// uses the dialog.
  final Future<bool> Function(core.FileChange change)? onShowChanges;

  /// Whether the card offers "Show changes": a file edit of a text file.
  /// Images, CAD models, documents, archives and other binary files are left
  /// out ([isTextFilePath]).
  static bool offersChanges(core.ToolCallInfo call) {
    if (!call.isFileEdit) return false;
    final String? path = call.editedPath;
    return path != null && isTextFilePath(path);
  }

  Future<void> _showChanges(BuildContext context, core.FileChange change) async {
    final bool shown = await onShowChanges?.call(change) ?? false;
    if (!shown && context.mounted) {
      await RecordedChangesView.showInDialog(context, change);
    }
  }

  Widget _changesButton(BuildContext context) {
    final core.FileChange? change = call.changes;
    return AppIconButton(
      key: const ValueKey<String>('tool-show-changes'),
      icon: Icons.difference_outlined,
      size: AppIconButtonSize.small,
      iconSize: 16,
      tooltip: change == null
          ? context.tr('chat.tool.changesNotRecorded', 'Changes were not recorded')
          : context.tr('chat.tool.showChanges', 'Show changes'),
      onPressed: change == null
          ? null
          : () => unawaited(_showChanges(context, change)),
    );
  }

  static AppActivityState stateOf(core.ToolCallInfo call) {
    if (call.isWaitingForApproval) return AppActivityState.waiting;
    return switch (call.status) {
      'completed' => AppActivityState.success,
      'failed' => AppActivityState.failure,
      'interrupted' => AppActivityState.stopped,
      _ => AppActivityState.running,
    };
  }

  static String stateLabelOf(BuildContext context, core.ToolCallInfo call) {
    if (call.isWaitingForApproval) {
      return context.tr(
        'chat.tool.waitingApproval',
        'Waiting for your approval',
      );
    }
    if (call.approval == 'denied') {
      return context.tr('chat.tool.denied', 'Denied');
    }
    return switch (call.status) {
      'completed' => context.tr('chat.tool.completed', 'Completed'),
      'failed' => context.tr('chat.tool.failed', 'Failed'),
      'interrupted' => context.tr(
        'chat.tool.interrupted',
        'Stopped before it finished',
      ),
      _ => context.tr('chat.tool.running', 'Running'),
    };
  }

  /// `read_filesystem_file` becomes "read filesystem file" when the engine
  /// sent no title (older records).
  static String titleOf(core.ToolCallInfo call) {
    final String? title = call.title;
    if (title != null && title.trim().isNotEmpty) return title;
    final String base = call.toolName.split('__').last.replaceAll('_', ' ');
    return base.trim().isEmpty ? call.toolName : base;
  }

  static String durationOf(int milliseconds) => milliseconds < 1000
      ? '$milliseconds ms'
      : '${(milliseconds / 1000).toStringAsFixed(1)} s';

  static String pretty(Object? value) {
    if (value is String) return value;
    try {
      return const JsonEncoder.withIndent('  ').convert(value);
    } on Object {
      return '$value';
    }
  }

  bool get _isSubAgent =>
      call.steps.isNotEmpty || call.toolName.startsWith('ask_');

  Widget? _details(BuildContext context) {
    final List<Widget> sections = <Widget>[
      if (call.arguments != null &&
          !(call.arguments is Map && (call.arguments! as Map).isEmpty))
        AppActivitySection(
          label: context.tr('chat.tool.input', 'Input'),
          text: pretty(call.arguments),
        ),
      if (call.steps.isNotEmpty) _StepList(steps: call.steps),
      if (call.output != null)
        AppActivitySection(
          label: _isSubAgent
              ? context.tr(
                  'chat.tool.resultReturned',
                  'Result returned to the assistant',
                )
              : context.tr('chat.tool.output', 'Output'),
          text: pretty(call.output),
        ),
      if (call.error != null)
        AppActivitySection(
          label: context.tr('chat.tool.error', 'Error'),
          text: call.error!,
          isError: true,
        ),
    ];
    if (sections.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: sections,
    );
  }

  @override
  Widget build(BuildContext context) {
    final int? duration = call.durationMs;
    return AppActivityCard(
      title: titleOf(call),
      state: stateOf(call),
      stateLabel: stateLabelOf(context, call),
      subtitle: call.approval == 'denied'
          ? context.tr('chat.tool.youDenied', 'You denied this call')
          : null,
      badges: <Widget>[
        if (_isSubAgent)
          AppBadge(
            context.tr('chat.tool.subAgent', 'Sub-agent'),
            icon: FluentIcons.bot_16_regular,
          ),
        if (call.approval == 'approved')
          AppBadge(
            context.tr('chat.tool.approved', 'Approved'),
            tone: AppBadgeTone.accent,
          ),
        if (call.approval == 'denied')
          AppBadge(
            context.tr('chat.tool.denied', 'Denied'),
            tone: AppBadgeTone.error,
          ),
        if (call.isWaitingForApproval)
          AppBadge(
            context.tr('chat.tool.needsApproval', 'Needs approval'),
            tone: AppBadgeTone.accent,
          ),
      ],
      meta: duration == null ? null : durationOf(duration),
      // A call that is still running stays open if it has steps to watch.
      initiallyExpanded: false,
      actions: <Widget>[if (offersChanges(call)) _changesButton(context)],
      child: _details(context),
    );
  }
}

/// What a sub-agent did, in order: its tool calls and the text it wrote.
final class _StepList extends StatelessWidget {
  const _StepList({required this.steps});

  final List<core.ToolStep> steps;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            context.tr('chat.tool.subAgentActivity', 'Sub-agent activity'),
            style: textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          for (final core.ToolStep step in steps)
            if (step.isMessage)
              AppActivitySection(
                label: context.tr('chat.tool.agentWrote', 'Agent wrote'),
                text: step.text ?? '',
                maxHeight: 200,
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: <Widget>[
                    Icon(
                      switch (step.status) {
                        'completed' => Icons.check_circle_outline,
                        'failed' => Icons.error_outline,
                        _ => Icons.pending_outlined,
                      },
                      size: 14,
                      color: step.status == 'failed'
                          ? colors.error
                          : colors.onSurfaceVariant,
                    ),
                    AppSpacing.controlGap,
                    Expanded(
                      child: Text(
                        step.title ?? context.tr('chat.tool.toolCall', 'tool call'),

                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall,
                      ),
                    ),
                    if (step.toolKind != null) AppBadge(step.toolKind!),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
