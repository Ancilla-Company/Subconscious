import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'code_commands.dart';

/// Asks which line to go to and returns the offset where that line starts, or
/// null if the user cancels.
Future<int?> askLineOffset(
  BuildContext context, {
  required String text,
  required int caret,
}) async {
  final int total = CodeCommands.lineStarts(text).length;
  final int? line = await showAppDialog<int>(
    context: context,
    builder: (BuildContext context) => GoToLineDialog(
      current: CodeCommands.lineNumberAt(text, caret),
      total: total,
    ),
  );
  if (line == null) return null;
  return CodeCommands.offsetOfLine(text, line);
}

/// Asks for a line number and pops it.
final class GoToLineDialog extends StatefulWidget {
  const GoToLineDialog({required this.current, required this.total});

  final int current;
  final int total;

  @override
  State<GoToLineDialog> createState() => _GoToLineDialogState();
}

final class _GoToLineDialogState extends State<GoToLineDialog> {
  late final TextEditingController _line = TextEditingController(
    text: '${widget.current}',
  );

  @override
  void initState() {
    super.initState();
    _line.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _line.text.length,
    );
  }

  @override
  void dispose() {
    _line.dispose();
    super.dispose();
  }

  void _go() {
    final int? number = int.tryParse(_line.text.trim());
    if (number == null) return;
    Navigator.of(context).pop(number.clamp(1, widget.total));
  }

  @override
  Widget build(BuildContext context) => AppDialog(
    title: context.tr('editor.goToLine.title', 'Go to line'),
    width: 280,
    content: AppTextField(
      controller: _line,
      autofocus: true,
      hintText: context.tr(
        'editor.goToLine.hint',
        'Line number (1 to {total})',
        args: <String, Object?>{'total': widget.total},
      ),
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
      ],
      onSubmitted: (String _) => _go(),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.tr('editor.goToLine.cancel', 'Cancel')),
      ),
      FilledButton(
        onPressed: _go,
        child: Text(context.tr('editor.goToLine.go', 'Go')),
      ),
    ],
  );
}
