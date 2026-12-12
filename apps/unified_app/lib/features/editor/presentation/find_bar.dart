import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'editor_announce.dart';
import 'find_model.dart';

/// The find and replace bar shown over a text editor.
///
/// It owns no text of its own: the editor passes the document text through
/// [textProvider], and acts on the matches and replacements the [model]
/// describes.
final class EditorFindBar extends StatefulWidget {
  const EditorFindBar({
    required this.model,
    required this.queryFocus,
    required this.textProvider,
    required this.anchorProvider,
    required this.onJump,
    required this.onReplace,
    required this.onReplaceAll,
    required this.onClose,
    super.key,
  });

  final FindModel model;
  final FocusNode queryFocus;

  /// The current document text.
  final String Function() textProvider;

  /// Where searching starts from, normally the caret.
  final int Function() anchorProvider;

  /// Selects and reveals a match.
  final void Function(TextRange match) onJump;
  final VoidCallback onReplace;
  final VoidCallback onReplaceAll;
  final VoidCallback onClose;

  @override
  State<EditorFindBar> createState() => _EditorFindBarState();
}

final class _EditorFindBarState extends State<EditorFindBar> {
  late final TextEditingController _query;
  late final TextEditingController _replacement;

  @override
  void initState() {
    super.initState();
    _query = TextEditingController(text: widget.model.query);
    _replacement = TextEditingController(text: widget.model.replacement);
    widget.model.addListener(_onModelChanged);
    widget.queryFocus.addListener(_onQueryFocus);
  }

  @override
  void didUpdateWidget(covariant EditorFindBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.removeListener(_onModelChanged);
      widget.model.addListener(_onModelChanged);
    }
    if (oldWidget.queryFocus != widget.queryFocus) {
      oldWidget.queryFocus.removeListener(_onQueryFocus);
      widget.queryFocus.addListener(_onQueryFocus);
    }
  }

  @override
  void dispose() {
    _announceTimer?.cancel();
    widget.model.removeListener(_onModelChanged);
    widget.queryFocus.removeListener(_onQueryFocus);
    _query.dispose();
    _replacement.dispose();
    super.dispose();
  }

  Timer? _announceTimer;
  String _announced = '';

  String _summary() {
    final FindModel model = widget.model;
    if (model.error != null) {
      return context.tr('editor.find.invalidPattern', 'Invalid pattern');
    }
    if (model.query.isEmpty) return '';
    if (model.matches.isEmpty) {
      return context.tr('editor.find.noResults', 'No results');
    }
    return context.tr(
      'editor.find.position',
      '{current} of {total}{more}',
      args: <String, Object?>{
        'current': model.current + 1,
        'total': model.matches.length,
        'more': model.capped ? '+' : '',
      },
    );
  }

  /// Says the match count about 400 ms after the search settles.
  void _scheduleAnnouncement() {
    _announceTimer?.cancel();
    _announceTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final String summary = _summary();
      if (summary.isEmpty || summary == _announced) return;
      _announced = summary;
      final FindModel model = widget.model;
      announceToScreenReader(
        context,
        model.error != null || model.matches.isEmpty
            ? summary
            : context.tr(
                'editor.find.matchAnnouncement',
                'Match {summary}',
                args: <String, Object?>{'summary': summary},
              ),
      );
    });
  }

  void _onModelChanged() {
    _scheduleAnnouncement();
    // The editor fills the query from the selection; mirror it in the field.
    if (_query.text != widget.model.query) {
      _query.value = TextEditingValue(
        text: widget.model.query,
        selection: TextSelection(
          baseOffset: 0,
          extentOffset: widget.model.query.length,
        ),
      );
    }
    if (mounted) setState(() {});
  }

  void _onQueryFocus() {
    if (widget.queryFocus.hasFocus) {
      _query.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _query.text.length,
      );
    }
  }

  void _configure({
    String? query,
    bool? caseSensitive,
    bool? wholeWord,
    bool? useRegex,
  }) {
    widget.model.configure(
      query: query,
      caseSensitive: caseSensitive,
      wholeWord: wholeWord,
      useRegex: useRegex,
      text: widget.textProvider(),
      anchor: widget.anchorProvider(),
    );
    final TextRange? match = widget.model.currentMatch;
    if (match != null) widget.onJump(match);
  }

  void _step({required bool forward}) {
    if (widget.model.matches.isEmpty) {
      // Matches may be stale if the text changed since the last search.
      widget.model.recompute(
        widget.textProvider(),
        anchor: widget.anchorProvider(),
      );
    }
    final TextRange? match = forward
        ? widget.model.next()
        : widget.model.previous();
    if (match != null) widget.onJump(match);
  }

  @override
  Widget build(BuildContext context) {
    final FindModel model = widget.model;
    final String summary = _summary();
    return AppFloatingSearchBar(
      controller: _query,
      focusNode: widget.queryFocus,
      hintText: context.tr('editor.find.hint', 'Find'),
      onChanged: (String value) => _configure(query: value),
      onNext: () => _step(forward: true),
      onPrevious: () => _step(forward: false),
      onClose: widget.onClose,
      closeTooltip: context.tr('editor.find.close', 'Close (Esc)'),
      leading: AppIconButton(
        icon: model.replaceVisible
            ? FluentIcons.chevron_down_20_regular
            : FluentIcons.chevron_right_20_regular,
        tooltip: model.replaceVisible
            ? context.tr('editor.find.hideReplace', 'Hide replace')
            : context.tr('editor.find.showReplace', 'Show replace'),
        onPressed: model.toggleReplace,
      ),
      toggles: <Widget>[
        AppTextToggle(
          label: 'Aa',
          tooltip: context.tr('editor.find.matchCase', 'Match case'),
          selected: model.caseSensitive,
          onPressed: () => _configure(caseSensitive: !model.caseSensitive),
        ),
        AppTextToggle(
          label: 'ab',
          tooltip: context.tr('editor.find.wholeWord', 'Whole word'),
          selected: model.wholeWord,
          underline: true,
          onPressed: () => _configure(wholeWord: !model.wholeWord),
        ),
        AppTextToggle(
          label: '.*',
          tooltip: context.tr(
            'editor.find.useRegex',
            'Use regular expression',
          ),
          selected: model.useRegex,
          onPressed: () => _configure(useRegex: !model.useRegex),
        ),
      ],
      status: summary,
      statusSemanticLabel: summary.isEmpty
          ? null
          : context.tr(
              'editor.find.resultsLabel',
              'Find results: {summary}',
              args: <String, Object?>{'summary': summary},
            ),
      statusIsError: model.error != null,
      below: model.replaceVisible
          ? Padding(
              // Under the field: past the 32 px chevron and the 4 px gap.
              padding: const EdgeInsets.only(top: 4, left: 36),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: CallbackShortcuts(
                      bindings: <ShortcutActivator, VoidCallback>{
                        const SingleActivator(LogicalKeyboardKey.enter):
                            widget.onReplace,
                      },
                      child: Semantics(
                        label: context.tr('editor.find.replaceWith', 'Replace with'),
                        child: AppTextField(
                          controller: _replacement,
                          hintText: context.tr('editor.find.replaceHint', 'Replace'),
                          height: 32,
                          onChanged: widget.model.setReplacement,
                          onEditingComplete: () {},
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    height: 32,
                    child: TextButton(
                      onPressed: model.matches.isEmpty ? null : widget.onReplace,
                      child: Text(context.tr('editor.find.replace', 'Replace')),
                    ),
                  ),
                  SizedBox(
                    height: 32,
                    child: TextButton(
                      onPressed:
                          model.matches.isEmpty ? null : widget.onReplaceAll,
                      child: Text(context.tr('editor.find.replaceAll', 'All')),
                    ),
                  ),
                ],
              ),
            )
          : null,
    );
  }
}
