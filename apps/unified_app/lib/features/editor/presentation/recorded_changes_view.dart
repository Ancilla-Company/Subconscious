import 'package:core_business_logic/core_business_logic.dart' show FileChange;
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// What one tool call did to a file, as the engine recorded it when the call
/// ran: the kit's [AppDiffView] with a line saying so. It is that call's
/// change, not a comparison with the file as it is now.
final class RecordedChangesView extends StatefulWidget {
  const RecordedChangesView({
    required this.change,
    required this.title,
    this.onClose,
    super.key,
  });

  final FileChange change;
  final String title;
  final VoidCallback? onClose;

  /// "Changes made by the assistant: 3 lines added, 1 removed." and the like.
  static String describe(BuildContext context, FileChange change) {
    final Map<String, Object?> args = <String, Object?>{
      'added': change.added,
      'removed': change.removed,
    };
    if (change.isCreated) {
      return context.tr(
        'editor.changes.created',
        'Created by this tool call: {added} lines added. This is the '
            'recorded change, not the file as it is now.',
        args: args,
      );
    }
    if (change.isDeleted) {
      return context.tr(
        'editor.changes.deleted',
        'Deleted by this tool call: {removed} lines removed. This is the '
            'recorded change.',
        args: args,
      );
    }
    return context.tr(
      'editor.changes.modified',
      'Changed by this tool call: {added} lines added, {removed} removed. '
          'This is the recorded change, not the file as it is now.',
      args: args,
    );
  }

  /// The file name at the end of [path].
  static String fileName(String path) =>
      path.replaceAll(r'\', '/').split('/').where((String s) => s.isNotEmpty).lastOrNull ??
      path;

  /// Shows [change] in a dialog, for a file the editor cannot open.
  static Future<void> showInDialog(BuildContext context, FileChange change) =>
      showAppDiffDialog(
        context: context,
        lines: parseUnifiedDiff(change.diff),
        title: fileName(change.path),
        subtitle: describe(context, change),
        truncated: change.truncated,
      );

  @override
  State<RecordedChangesView> createState() => _RecordedChangesViewState();
}

final class _RecordedChangesViewState extends State<RecordedChangesView> {
  late List<AppDiffLine> _lines = parseUnifiedDiff(widget.change.diff);

  @override
  void didUpdateWidget(RecordedChangesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.change, widget.change)) {
      _lines = parseUnifiedDiff(widget.change.diff);
    }
  }

  @override
  Widget build(BuildContext context) => AppDiffView(
    lines: _lines,
    title: widget.title,
    subtitle: RecordedChangesView.describe(context, widget.change),
    truncated: widget.change.truncated,
    autofocus: true,
    onClose: widget.onClose,
    closeTooltip: context.tr(
      'editor.changes.close',
      'Close changes and return to the file',
    ),
  );
}
