import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../dashboard/controller/dashboard_controller.dart';

/// The threads of the chosen workspace (or of every workspace), newest first.
/// The header has the title, the workspace picker and, at the far right, a
/// close button; a search box under it filters the list by title (and, in the
/// all-workspaces list, by workspace name). The chat panel shows it in place of
/// the conversation while its threads button is on.
final class ThreadsList extends StatefulWidget {
  const ThreadsList({
    required this.controller,
    this.minTouchTarget,
    this.showWorkspacePicker = true,
    this.onThreadSelected,
    this.edgePadding = 8,
    super.key,
  });

  final DashboardController controller;

  /// Left/right inset of the header row, search field and list, matching
  /// the host panel's own header so its buttons, the search field and the
  /// list's scrollbar all line up at the same edge. The chat panel passes
  /// its own computed gutter; a standalone page keeps the 8 dp default that
  /// the chat header itself uses.
  final double edgePadding;

  /// Minimum height of every row (the touch layouts pass 48); null keeps the
  /// compact desktop size.
  final double? minTouchTarget;

  /// Whether the header carries the workspace picker. The desktop shell turns it
  /// off while the title bar has one (the normal window); the chat-only window
  /// and the phone layout have none, so they keep it.
  final bool showWorkspacePicker;

  /// Runs after a thread is chosen. The mobile flyout uses this to return to
  /// the chat page and close itself; the inline chat list leaves it null.
  final Future<void> Function()? onThreadSelected;

  @override
  State<ThreadsList> createState() => _ThreadsListState();
}

final class _ThreadsListState extends State<ThreadsList> {
  final TextEditingController _search = TextEditingController();

  DashboardController get controller => widget.controller;
  double? get minTouchTarget => widget.minTouchTarget;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (BuildContext context, Widget? child) => Column(
      children: <Widget>[
        _header(context),
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.edgePadding,
            0,
            widget.edgePadding,
            8,
          ),
          // Outside the form theme the field would lose its border.
          child: AppFormTheme(
            child: AppSearchField(
              controller: _search,
              hintText: context.tr('chat.threads.searchHint', 'Search threads'),
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        Expanded(child: _body(context)),
      ],
    ),
  );

  Widget _header(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      // A fixed width: a loose Flexible would leave its unused share of the
      // row to the right of the close button. The picker takes at most 142
      // and leaves the title room in a narrow panel.
      final double pickerWidth = (constraints.maxWidth * 0.42).clamp(
        80.0,
        142.0,
      );
      return AppPanelHeader(
        title: context.tr('chat.threads.title', 'Threads'),
        horizontalPadding: widget.edgePadding,
        actions: <Widget>[
          if (widget.showWorkspacePicker) ...<Widget>[
            SizedBox(width: pickerWidth, child: _workspacePicker(context)),
          ],
          AppIconButton(
            tooltip: context.tr('chat.threads.close', 'Close threads'),
            icon: FluentIcons.dismiss_20_regular,
            minTouchTarget: minTouchTarget,
            onPressed: () => controller.setThreadsListVisible(false),
          ),
        ],
      );
    },
  );
  Widget _workspacePicker(BuildContext context) {
    final String allWorkspaces = context.tr(
      'chat.threads.allWorkspaces',
      'All workspaces',
    );
    final String activeUuid = controller.threadsWorkspace?.uuid ?? '';
    return AppPickerButton<String>(
      icon: FluentIcons.folder_20_regular,
      label: controller.threadsWorkspace?.name ?? allWorkspaces,
      tooltip: context.tr(
        'chat.threads.workspaceTooltip',
        'Workspace of the threads',
      ),
      height: minTouchTarget == null || minTouchTarget! < 32
          ? 32
          : minTouchTarget!,
      items: <AppMenuItem<String>>[
        AppMenuItem<String>(
          value: '',
          label: allWorkspaces,
          icon: FluentIcons.apps_20_regular,
          selected: activeUuid.isEmpty,
        ),
        for (final Workspace workspace in controller.workspaces)
          AppMenuItem<String>(
            value: workspace.uuid,
            label: workspace.name,
            icon: FluentIcons.folder_20_regular,
            selected: activeUuid == workspace.uuid,
          ),
      ],
      onSelected: (String uuid) {
        Workspace? workspace;
        for (final Workspace candidate in controller.workspaces) {
          if (candidate.uuid == uuid) {
            workspace = candidate;
            break;
          }
        }
        // The list stays open: switching the workspace only changes which
        // threads it shows.
        controller.selectThreadWorkspace(workspace);
      },
    );
  }

  List<ThreadInfo> _matches() {
    final String query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return controller.threads;
    return <ThreadInfo>[
      for (final ThreadInfo thread in controller.threads)
        if ((thread.title ?? '').toLowerCase().contains(query) ||
            (controller.threadsWorkspace == null &&
                (controller.workspaceName(thread.workspaceUuid) ?? '')
                    .toLowerCase()
                    .contains(query)))
          thread,
    ];
  }

  Widget _body(BuildContext context) {
    if (!controller.isConnected && controller.threads.isEmpty) {
      return _Message(
        context.tr(
          'chat.threads.needsEngine',
          'Threads are available when the engine is connected.',
        ),
      );
    }
    if (controller.isLoadingThreads) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (controller.threadsError != null) {
      return _Message(
        context.tr('chat.threads.loadError', "Couldn't load threads."),
        action: OutlinedButton(
          onPressed: () => controller.selectThreadWorkspace(
            controller.threadsWorkspace,
            remember: false,
          ),
          child: Text(context.tr('chat.threads.retry', 'Retry')),
        ),
      );
    }
    if (controller.threads.isEmpty) {
      return _Message(context.tr('chat.threads.empty', 'No threads yet.'));
    }
    final List<ThreadInfo> matches = _matches();
    if (matches.isEmpty) {
      return _Message(
        context.tr(
          'chat.threads.noMatch',
          'No threads match “{query}”.',
          args: <String, Object?>{'query': _search.text.trim()},
        ),
      );
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(
        widget.edgePadding,
        0,
        widget.edgePadding,
        12,
      ),
      itemCount: matches.length,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: 4),
      itemBuilder: (BuildContext context, int index) {
        final ThreadInfo thread = matches[index];
        return AppListRow(
          selected: controller.selectedThread?.uuid == thread.uuid,
          title: thread.title?.trim().isNotEmpty ?? false
              ? thread.title!
              : context.tr('chat.threads.untitled', 'Untitled thread'),

          // In the all-workspaces list each thread says where it belongs.
          subtitle: controller.threadsWorkspace == null
              ? controller.workspaceName(thread.workspaceUuid)
              : null,
          // Pointer layouts use the height of a sidebar button; touch layouts
          // keep their larger tap target.
          dense: minTouchTarget == null,
          minHeight: minTouchTarget,
          onTap: () async {
            await controller.selectThread(thread);
            await widget.onThreadSelected?.call();
          },
        );
      },
    );
  }
}

final class _Message extends StatelessWidget {
  const _Message(this.message, {this.action});

  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      child: AppEmptyMessage(message, action: action),
    ),
  );
}
