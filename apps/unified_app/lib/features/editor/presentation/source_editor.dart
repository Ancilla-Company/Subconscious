import 'dart:async';
import 'dart:ui' as ui show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../controller/editor_document_store.dart';
import '../controller/editor_tab.dart';
import 'code_commands.dart';
import 'cursor_announcer.dart';
import 'editor_dictation.dart';
import 'editor_fonts.dart';
import 'editor_overlay.dart';
import 'editor_scrolling.dart';
import 'editor_text_controller.dart';
import 'editor_toolbar.dart';
import 'find_bar.dart';
import 'find_model.dart';
import 'go_to_line_dialog.dart';
import 'indent_style.dart';
import 'markdown/markdown_commands.dart';
import 'markdown/markdown_preview.dart';
import 'markdown/markdown_ribbon.dart';
import 'markdown/markdown_table_overlay.dart';
import 'text_ribbon.dart';

/// Finds the state of the text field inside [context], to reach the scroll
/// helpers that a text field does not expose directly.
EditableTextState? findEditableTextState(BuildContext? context) {
  if (context is! Element) return null;
  EditableTextState? found;
  void visit(Element element) {
    if (found != null) return;
    if (element is StatefulElement && element.state is EditableTextState) {
      found = element.state as EditableTextState;
      return;
    }
    element.visitChildren(visit);
  }

  context.visitChildren(visit);
  return found;
}

/// A source-first editor for markdown and plain text.
///
/// The text is edited exactly as it is stored: markdown keeps its syntax
/// characters, which are styled rather than hidden, so nothing is rewritten
/// behind the user's back. Both kinds get find and replace, undo, selection
/// by double and triple click, and a Tab key that indents.
final class SourceEditor extends StatefulWidget {
  const SourceEditor({
    required this.store,
    required this.tab,
    required this.markdown,
    this.viewMode = MarkdownViewMode.edit,
    this.onViewModeChanged,
    this.autofocus = false,
    this.trailing = const <Widget>[],
    this.insertion,
    this.wrap = true,
    this.onWrapChanged,
    this.notices = const <Widget>[],
    super.key,
  });

  /// Notices floating over the top of the text, below the toolbar.
  final List<Widget> notices;

  /// Whether long lines of a plain text file wrap. Markdown always wraps.
  final bool wrap;
  final ValueChanged<bool>? onWrapChanged;

  final EditorDocumentStore store;
  final TextTab tab;

  /// Tools pinned to the right of the toolbar (dictation, save). With none
  /// and no markdown ribbon there is no toolbar at all.
  final List<Widget> trailing;

  /// Receives the editor's insert-at-caret, for dictation.
  final EditorInsertion? insertion;

  /// Whether this is a markdown file, which adds the ribbon, live styling,
  /// list continuation and the preview.
  final bool markdown;
  final MarkdownViewMode viewMode;
  final ValueChanged<MarkdownViewMode>? onViewModeChanged;
  final bool autofocus;

  @override
  State<SourceEditor> createState() => _SourceEditorState();
}

final class _SourceEditorState extends State<SourceEditor> {
  /// The field's padding. No padding on the right, so the field runs to the
  /// panel edge; the top and bottom scroll with the text.
  static const EdgeInsets _fieldPadding = EdgeInsets.fromLTRB(20, 16, 0, 16);

  late final EditorTextController _controller;
  late final ScrollController _scroll;
  late final List<TextInputFormatter> _formatters;
  final FocusNode _focus = FocusNode(debugLabel: 'editor text');
  final FocusNode _findFocus = FocusNode(debugLabel: 'editor find');
  final FindModel _find = FindModel();
  final GlobalKey _fieldKey = GlobalKey();
  final ScrollController _horizontal = ScrollController();
  String _lastText = '';
  String _longestLine = '';
  final CursorAnnouncer _caret = CursorAnnouncer();

  TextTab get _tab => widget.tab;

  void _announcePosition() => _caret.announceNow(
    context,
    _controller.text,
    _controller.selection.isValid ? _controller.selection.extentOffset : 0,
  );

  @override
  void initState() {
    super.initState();
    final TextTab tab = widget.tab;
    _lastText = tab.text;
    if (!widget.markdown && !widget.wrap) {
      _longestLine = CodeCommands.longestLine(tab.text);
    }
    final bool rawBreaks = !tab.crlf && tab.text.contains('\r');
    _formatters = <TextInputFormatter>[
      if (!rawBreaks) const NormalizeNewlinesFormatter(),
      if (widget.markdown) const MarkdownEnterFormatter(),
    ];
    _controller = widget.markdown
        ? MarkdownTextController(text: tab.text, styled: !tab.isLarge)
        : EditorTextController(text: tab.text);
    final int length = tab.text.length;
    if (tab.selection.isValid) {
      _controller.selection = TextSelection(
        baseOffset: tab.selection.baseOffset.clamp(0, length),
        extentOffset: tab.selection.extentOffset.clamp(0, length),
      );
    }
    _scroll = PaddedViewportScrollController(
      padding: _fieldPadding.vertical,
      initialScrollOffset: tab.scrollOffset,
    )..addListener(_rememberScroll);
    _controller.addListener(_onControllerChanged);
    _find.addListener(_onFindChanged);
    widget.insertion?.attach(this, _insertDictated);
    if (tab.scrollOffset == 0 &&
        tab.selection.isValid &&
        tab.selection.start > 0) {
      // A restored caret far down the file should be in view.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(_controller.selection.extentOffset);
      });
    }
  }

  @override
  void didUpdateWidget(covariant SourceEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wrap != widget.wrap && !widget.wrap && !widget.markdown) {
      // The longest line is only followed while lines do not wrap.
      _longestLine = CodeCommands.longestLine(_controller.text);
    }
  }

  @override
  void dispose() {
    widget.insertion?.detach(this);
    _find.removeListener(_onFindChanged);
    _controller.removeListener(_onControllerChanged);
    _scroll.removeListener(_rememberScroll);
    if (_controller.selection.isValid) _tab.selection = _controller.selection;
    _find.dispose();
    _controller.dispose();
    _scroll.dispose();
    _horizontal.dispose();
    _caret.dispose();
    _focus.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  void _rememberScroll() {
    if (_scroll.hasClients) _tab.scrollOffset = _scroll.offset;
  }

  void _onControllerChanged() {
    final String text = _controller.text;
    final TextSelection selection = _controller.selection;
    widget.store.edited(_tab, text, selection);
    if (selection.isValid && _focus.hasFocus) {
      _caret.caretMoved(context, text, selection.extentOffset);
    }
    if (identical(text, _lastText) || text == _lastText) return;
    _lastText = text;
    if (!widget.markdown && !widget.wrap) {
      final String longest = CodeCommands.longestLine(text);
      if (longest != _longestLine) setState(() => _longestLine = longest);
    }
    final EditorTextController controller = _controller;
    if (controller is MarkdownTextController) {
      controller.styled = !_tab.isLarge;
    }
    if (_find.visible) {
      _find.recompute(text, anchor: selection.isValid ? selection.start : 0);
    }
  }

  void _onFindChanged() {
    _controller.setMatches(
      _find.visible ? _find.highlights : const <TextRange>[],
      _find.visible ? _find.highlightedCurrent : -1,
    );
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------------------
  // Editing
  // ---------------------------------------------------------------------------

  void _apply(TextEditingValue value) {
    _controller.value = value.copyWith(composing: TextRange.empty);
    _focus.requestFocus();
  }

  void _insertDictated(String text) =>
      _apply(insertDictatedText(_controller.value, text));

  void _inline(InlineMark mark) =>
      _apply(MarkdownCommands.toggleInline(_controller.value, mark));

  void _heading(int level) =>
      _apply(MarkdownCommands.setHeading(_controller.value, level));

  void _prefix(LinePrefix kind) =>
      _apply(MarkdownCommands.toggleLinePrefix(_controller.value, kind));

  void _codeBlock() =>
      _apply(MarkdownCommands.insertCodeBlock(_controller.value));

  void _link() => _apply(MarkdownCommands.insertLink(_controller.value));

  // Line commands of a plain text file, the same keys as in the code editor.

  void _reveal0() {
    final TextSelection selection = _controller.selection;
    if (selection.isValid) _reveal(selection.extentOffset);
  }

  void _edit(TextEditingValue? edit) {
    if (edit == null) return;
    _apply(edit);
    _reveal0();
  }

  void _move({required bool up}) =>
      _edit(CodeCommands.moveLines(_controller.value, up: up));

  void _copyLines({required bool up}) =>
      _edit(CodeCommands.copyLines(_controller.value, up: up));

  void _deleteLines() => _edit(CodeCommands.deleteLines(_controller.value));

  void _insertLine({required bool above}) => _edit(
    CodeCommands.insertLine(
      _controller.value,
      above: above,
      indent: _plainIndent,
      indentAfterColon: false,
      smartIndent: false,
    ),
  );

  void _selectLine() => _edit(CodeCommands.selectLine(_controller.value));

  /// What Enter copies in plain text: the indentation of the line, nothing
  /// more (no extra level after a bracket).
  static const IndentStyle _plainIndent = IndentStyle(useTabs: false, width: 4);

  Future<void> _goToLine() async {
    final int? offset = await askLineOffset(
      context,
      text: _controller.text,
      caret: _controller.selection.isValid
          ? _controller.selection.extentOffset
          : 0,
    );
    if (offset == null || !mounted) return;
    _controller.selection = TextSelection.collapsed(offset: offset);
    _focus.requestFocus();
    _reveal(offset);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final bool enter =
        !widget.markdown &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter);
    if (event.logicalKey != LogicalKeyboardKey.tab && !enter) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final TextEditingValue value = _controller.value;
    if (value.composing.isValid && !value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (enter) {
      _apply(
        CodeCommands.enter(
          value,
          indent: _plainIndent,
          indentAfterColon: false,
          smartIndent: false,
        ),
      );
      _reveal0();
      return KeyEventResult.handled;
    }
    final bool outdent = keyboard.isShiftPressed;
    final TextEditingValue? result = widget.markdown
        ? MarkdownCommands.indent(value, outdent: outdent)
        : PlainTextCommands.indent(value, outdent: outdent);
    if (result != null) _apply(result);
    return KeyEventResult.handled;
  }

  // ---------------------------------------------------------------------------
  // Find and replace
  // ---------------------------------------------------------------------------

  void _openFind({bool replace = false}) {
    final TextSelection selection = _controller.selection;
    String seed = '';
    if (selection.isValid && !selection.isCollapsed) {
      final String selected = _controller.text.substring(
        selection.start,
        selection.end,
      );
      if (!selected.contains('\n') && selected.length <= 200) seed = selected;
    }
    _find.show(replace: replace);
    _find.configure(
      query: seed.isEmpty ? _find.query : seed,
      text: _controller.text,
      anchor: selection.isValid ? selection.start : 0,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
    });
  }

  void _closeFind() {
    _find.hide();
    _focus.requestFocus();
  }

  void _jump(TextRange match) {
    _controller.selection = TextSelection(
      baseOffset: match.start,
      extentOffset: match.end,
    );
    _reveal(match.start);
  }

  void _reveal(int offset) {
    final EditableTextState? state = findEditableTextState(
      _fieldKey.currentContext,
    );
    final int length = _controller.text.length;
    state?.bringIntoView(TextPosition(offset: offset.clamp(0, length)));
  }

  void _findNext() {
    if (!_find.visible) {
      _openFind();
      return;
    }
    final TextRange? match = _find.next();
    if (match != null) _jump(match);
  }

  void _findPrevious() {
    if (!_find.visible) {
      _openFind();
      return;
    }
    final TextRange? match = _find.previous();
    if (match != null) _jump(match);
  }

  void _replaceCurrent() {
    final ({String text, int caret})? result = _find.replaceCurrent(
      _controller.text,
    );
    if (result == null) return;
    _controller.value = TextEditingValue(
      text: result.text,
      selection: TextSelection.collapsed(offset: result.caret),
    );
    _find.recompute(result.text, anchor: result.caret);
    final TextRange? match = _find.currentMatch;
    if (match != null) _jump(match);
    // The Replace buttons disable themselves when nothing is left to replace,
    // which would drop the focus, so keep it in the find field.
    _findFocus.requestFocus();
  }

  void _replaceAll() {
    final String? replaced = _find.replaceAll(_controller.text);
    if (replaced == null) return;
    final int caret = _controller.selection.isValid
        ? _controller.selection.start.clamp(0, replaced.length)
        : 0;
    _controller.value = TextEditingValue(
      text: replaced,
      selection: TextSelection.collapsed(offset: caret),
    );
    _find.recompute(replaced, anchor: caret);
    _findFocus.requestFocus();
  }

  // ---------------------------------------------------------------------------
  // Building
  // ---------------------------------------------------------------------------

  Map<ShortcutActivator, VoidCallback> _bindings(bool editable) {
    if (!editable) return const <ShortcutActivator, VoidCallback>{};
    SingleActivator mod(LogicalKeyboardKey key, {bool shift = false}) =>
        SingleActivator(
          key,
          control: !usesCommandKey,
          meta: usesCommandKey,
          shift: shift,
        );
    return <ShortcutActivator, VoidCallback>{
      mod(LogicalKeyboardKey.keyF): _openFind,
      // Cmd+H hides the app on macOS, so replace moves to Cmd+Option+F there.
      (usesCommandKey
          ? const SingleActivator(
              LogicalKeyboardKey.keyF,
              meta: true,
              alt: true,
            )
          : mod(LogicalKeyboardKey.keyH)): () =>
          _openFind(replace: true),
      // Say "Line X, column Y of N lines" (Ctrl+Shift+G, Cmd+Shift+G).
      mod(LogicalKeyboardKey.keyG, shift: true): _announcePosition,
      const SingleActivator(LogicalKeyboardKey.f3): _findNext,
      const SingleActivator(LogicalKeyboardKey.f3, shift: true): _findPrevious,
      if (!widget.markdown) ...<ShortcutActivator, VoidCallback>{
        mod(LogicalKeyboardKey.keyG): () => unawaited(_goToLine()),
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
            _move(up: true),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            _move(up: false),
        const SingleActivator(
          LogicalKeyboardKey.arrowUp,
          alt: true,
          shift: true,
        ): () =>
            _copyLines(up: true),
        const SingleActivator(
          LogicalKeyboardKey.arrowDown,
          alt: true,
          shift: true,
        ): () =>
            _copyLines(up: false),
        mod(LogicalKeyboardKey.keyK, shift: true): _deleteLines,
        mod(LogicalKeyboardKey.enter): () => _insertLine(above: false),
        mod(LogicalKeyboardKey.enter, shift: true): () =>
            _insertLine(above: true),
        mod(LogicalKeyboardKey.keyL): _selectLine,
        const SingleActivator(LogicalKeyboardKey.keyZ, alt: true): () =>
            widget.onWrapChanged?.call(!widget.wrap),
      },
      if (widget.markdown) ...<ShortcutActivator, VoidCallback>{
        mod(LogicalKeyboardKey.keyB): () => _inline(InlineMark.bold),
        mod(LogicalKeyboardKey.keyI): () => _inline(InlineMark.italic),
        mod(LogicalKeyboardKey.keyE): () => _inline(InlineMark.code),
        mod(LogicalKeyboardKey.keyX, shift: true): () =>
            _inline(InlineMark.strike),
        mod(LogicalKeyboardKey.keyK): _link,
        mod(LogicalKeyboardKey.digit0): () => _heading(0),
        mod(LogicalKeyboardKey.digit1): () => _heading(1),
        mod(LogicalKeyboardKey.digit2): () => _heading(2),
        mod(LogicalKeyboardKey.digit3): () => _heading(3),
        mod(LogicalKeyboardKey.digit4): () => _heading(4),
        mod(LogicalKeyboardKey.digit5): () => _heading(5),
        mod(LogicalKeyboardKey.digit6): () => _heading(6),
        mod(LogicalKeyboardKey.keyL, shift: true): () =>
            _prefix(LinePrefix.bullet),
        mod(LogicalKeyboardKey.keyO, shift: true): () =>
            _prefix(LinePrefix.numbered),
        mod(LogicalKeyboardKey.keyT, shift: true): () =>
            _prefix(LinePrefix.task),
        mod(LogicalKeyboardKey.keyQ, shift: true): () =>
            _prefix(LinePrefix.quote),
        mod(LogicalKeyboardKey.keyK, shift: true): _codeBlock,
      },
    };
  }

  TextStyle _textStyle(ThemeData theme) {
    final ColorScheme colors = theme.colorScheme;
    if (widget.markdown) {
      return (theme.textTheme.bodyLarge ?? const TextStyle()).copyWith(
        fontSize: 15,
        height: 1.55,
        color: colors.onSurface,
      );
    }
    return TextStyle(
      fontFamily: editorMonospaceFamily,
      fontFamilyFallback: editorMonospaceFallback,
      fontSize: 13.5,
      height: 1.5,
      color: colors.onSurface,
    );
  }

  Widget _field(ThemeData theme) {
    // ONE scrollbar, from the top of the editor to the bottom of the window,
    // and the top and bottom padding scrolls with the text.
    //
    // A TextField's contentPadding sits outside its own scroll viewport, so on
    // its own the 16 px at the bottom never scrolls and the field's scrollbar
    // stops short of the window's edge. So:
    // * the field does not clip to its viewport (clipBehavior: none): lines
    //   scroll on through the padding to the edge, and the ClipRect here
    //   stops them at the editor's bounds;
    // * the field's own scrollbar is turned off (NoScrollbarBehavior) and this
    //   one Scrollbar, on the same controller, covers the editor;
    // * a Scrollbar's track is as long as the scroll viewport, not the widget,
    //   so the controller counts the padding into the viewport
    //   (PaddedViewportScrollController) and the track reaches the bottom.
    // Never add a second Scrollbar or a scroll view around this field: that is
    // the double scrollbar. See editor_scrolling.dart.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Semantics(
        container: true,
        label: widget.markdown
            ? context.tr(
                'editor.markdown.label',
                'Markdown editor, {name}',
                args: <String, Object?>{'name': _tab.name},
              )
            : context.tr(
                'editor.text.label',
                'Text editor, {name}',
                args: <String, Object?>{'name': _tab.name},
              ),
        child: ClipRect(
        child: Scrollbar(
          key: const ValueKey<String>('source-editor-scrollbar'),
          controller: _scroll,
          // Inside the sideways scroll of an unwrapped file the text's own
          // scroll is one level down, so any vertical scroll counts.
          notificationPredicate: (ScrollNotification n) =>
              n.metrics.axis == Axis.vertical,
          // A multiline field always asks for its own bar; this behaviour
          // draws none, so the bar above is the only one.
          child: ScrollConfiguration(
            behavior: const NoScrollbarBehavior(),
            child: _editorArea(theme),
          ),
        ),
        ),
      ),
    );
  }

  /// The text field, wrapped to the editor's width, or (plain text with word
  /// wrap off) in a sideways scroll sized by its longest line.
  Widget _editorArea(ThemeData theme) {
    final Widget field = _textField(theme);
    if (widget.markdown || widget.wrap) return field;
    final TextStyle style = _textStyle(theme);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => Scrollbar(
        controller: _horizontal,
        notificationPredicate: (ScrollNotification n) =>
            n.metrics.axis == Axis.horizontal,
        child: SingleChildScrollView(
          controller: _horizontal,
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            // The longest line sets the width: an invisible, zero-height
            // copy of it, as the code editor does.
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 0),
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: _fieldPadding.left,
                        right: 24,
                      ),
                      child: Text(
                        _longestLine,
                        style: style,
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                  Expanded(child: field),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _textField(ThemeData theme) {
    return TextField(
      key: _fieldKey,
      controller: _controller,
      focusNode: _focus,
      scrollController: _scroll,
      clipBehavior: Clip.none,
      autofocus: widget.autofocus,
      contextMenuBuilder: appTextSelectionContextMenuBuilder,
      maxLines: null,
      // Selection boxes span the whole line, which also lets the table
      // overlay read where each line of a table starts and ends.
      selectionHeightStyle: ui.BoxHeightStyle.max,
      expands: true,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      style: _textStyle(theme),
      cursorColor: theme.colorScheme.primary,
      inputFormatters: _formatters,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      decoration: const InputDecoration(
        isCollapsed: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        contentPadding: _fieldPadding,
        // The form theme is compact, and a compact field takes 8 px off its
        // padding; the scroll controller counts exactly _fieldPadding into
        // the viewport, so the field keeps standard density.
        visualDensity: VisualDensity.standard,
      ),
    );
  }

  Widget _preview() => ListenableBuilder(
    listenable: _controller,
    builder: (BuildContext context, Widget? child) =>
        MarkdownPreview(text: _controller.text),
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final MarkdownViewMode mode = widget.markdown
        ? widget.viewMode
        : MarkdownViewMode.edit;
    final bool editable = mode != MarkdownViewMode.preview;

    final Widget pane = Stack(
      children: <Widget>[
        Positioned.fill(child: _field(theme)),
        if (_controller case final MarkdownTextController markdown)
          Positioned.fill(
            child: MarkdownTableOverlay(
              controller: markdown,
              scroll: _scroll,
              locateEditable: () =>
                  findEditableTextState(_fieldKey.currentContext)
                      ?.renderEditable,
              onActivate: (int offset) {
                _controller.selection = TextSelection.collapsed(
                  offset: offset.clamp(0, _controller.text.length),
                );
                _focus.requestFocus();
              },
            ),
          ),
      ],
    );
    final Widget body = switch (mode) {
      MarkdownViewMode.edit => pane,
      MarkdownViewMode.preview => _preview(),
      MarkdownViewMode.split => Row(
        children: <Widget>[
          Expanded(child: pane),
          VerticalDivider(width: 1, color: colors.outlineVariant),
          Expanded(child: _preview()),
        ],
      ),
    };

    return CallbackShortcuts(
      bindings: _bindings(editable),
      child: Column(
        children: <Widget>[
          if (widget.markdown)
            Padding(
              padding: editorToolbarPadding,
              child: SizedBox(
                width: double.infinity,
                child: MarkdownRibbon(
                  mode: mode,
                  onModeChanged: (MarkdownViewMode next) =>
                      widget.onViewModeChanged?.call(next),
                  onInline: _inline,
                  onHeading: _heading,
                  onPrefix: _prefix,
                  onCodeBlock: _codeBlock,
                  onLink: _link,
                  onFind: _openFind,
                  trailing: widget.trailing,
                ),
              ),
            )
          else
            Padding(
              padding: editorToolbarPadding,
              child: SizedBox(
                width: double.infinity,
                child: TextRibbon(
                  wrap: widget.wrap,
                  onWrapChanged: (bool value) =>
                      widget.onWrapChanged?.call(value),
                  onFind: _openFind,
                  onGoToLine: () => unawaited(_goToLine()),
                  onMoveUp: () => _move(up: true),
                  onMoveDown: () => _move(up: false),
                  onDuplicate: () => _copyLines(up: false),
                  onDeleteLine: _deleteLines,
                  trailing: widget.trailing,
                ),
              ),
            ),
          Expanded(
            child: Stack(
              children: <Widget>[
                Positioned.fill(child: body),
                EditorOverlay(
                  notices: widget.notices,
                  find: _find.visible
                      ? EditorFindBar(
                          model: _find,
                          queryFocus: _findFocus,
                          textProvider: () => _controller.text,
                          anchorProvider: () => _controller.selection.isValid
                              ? _controller.selection.start
                              : 0,
                          onJump: _jump,
                          onReplace: _replaceCurrent,
                          onReplaceAll: _replaceAll,
                          onClose: _closeFind,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
