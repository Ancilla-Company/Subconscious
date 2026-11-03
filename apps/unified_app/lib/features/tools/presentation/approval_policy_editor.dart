import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// What each kind of tool action does: Off, Ask or Allow, plus the tools the
/// user chose to always allow, which can be taken back here.
final class ApprovalPolicyEditor extends StatelessWidget {
  const ApprovalPolicyEditor({
    required this.policy,
    required this.onChanged,
    this.remembered,
    this.onRevoke,
    this.enabled = true,
    super.key,
  });

  final ApprovalPolicy policy;
  final ValueChanged<ApprovalPolicy> onChanged;

  /// The tools always allowed in this workspace, or null while they load.
  final List<RememberedPermission>? remembered;

  /// Takes back an always-allowed tool. Null hides the Revoke buttons.
  final ValueChanged<RememberedPermission>? onRevoke;
  final bool enabled;

  static const Map<ToolOperation, String> _hints = <ToolOperation, String>{
    ToolOperation.create: 'Add something new: a note, a todo, a file.',
    ToolOperation.read: 'Look at something without changing it.',
    ToolOperation.update: 'Change something, or run a command.',
    ToolOperation.delete: 'Remove something.',
  };

  Widget _row(BuildContext context, ToolOperation operation) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.control),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        spacing: AppSpacing.row,
        runSpacing: AppSpacing.control,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 140, maxWidth: 260),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(operation.label),
                Text(
                  _hints[operation]!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IgnorePointer(
            ignoring: !enabled,
            child: AppSegmentedControl<ToolPolicy>(
              expand: false,
              selected: policy.of(operation),
              onChanged: (ToolPolicy value) =>
                  onChanged(policy.withOperation(operation, value)),
              segments: <AppSegment<ToolPolicy>>[
                for (final ToolPolicy value in ToolPolicy.values)
                  AppSegment<ToolPolicy>(value: value, label: value.label),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _rememberedList(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<RememberedPermission>? items = remembered;
    if (items == null) {
      return const LinearProgressIndicator();
    }
    if (items.isEmpty) {
      return Text(
        'Nothing yet. Choose Always allow when a tool asks, and it appears '
        'here.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final RememberedPermission item in items)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(item.tool, overflow: TextOverflow.ellipsis),
                      Text(
                        item.operation.isEmpty
                            ? 'Always allowed'
                            : 'Always allowed · ${item.operation}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onRevoke != null)
                  AppIconButton(
                    tooltip: 'Stop always allowing ${item.tool}',
                    icon: FluentIcons.dismiss_20_regular,
                    onPressed: enabled ? () => onRevoke!(item) : null,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const AppFieldLabel('Tool permissions'),
        Text(
          'Off hides the tool from the assistant. Ask has you approve each '
          'call. Allow runs it without asking.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.row),
        for (final ToolOperation operation in ToolOperation.values)
          _row(context, operation),
        const SizedBox(height: AppSpacing.row),
        const AppFieldLabel('Always allowed'),
        _rememberedList(context),
      ],
    );
  }
}
