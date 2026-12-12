import 'dart:async';
import 'dart:ui' as ui show BoxHeightStyle;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:flutter_highlight/themes/monokai-sublime.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../controller/editor_document_store.dart';
import '../controller/editor_tab.dart';
import 'code_auto_close.dart';
import 'code_commands.dart';
import 'code_gutter.dart';
import 'code_ribbon.dart';
import 'cursor_announcer.dart';
import 'editor_dictation.dart';
import 'editor_fonts.dart';
import 'editor_overlay.dart';
import 'editor_scrolling.dart';
import 'editor_toolbar.dart';
import 'find_bar.dart';
import 'find_model.dart';
import 'go_to_line_dialog.dart';
import 'indent_style.dart';
import 'language_modes.dart';
import 'markdown/markdown_commands.dart';
import 'markdown/markdown_ribbon.dart' show usesCommandKey;
import 'source_editor.dart' show findEditableTextState;
import 'workspace_code_controller.dart';

/// A syntax-highlighting editor for source code.
///
/// It is a plain text field driven by the code editor package's controller,
/// which supplies the highlighting, folding and undo. The field, its padding
/// and its scrollbar are the same as the markdown editor's, and the line
/// numbers are drawn beside it from its own layout, so lines can wrap.
///
/// The controller only acts on what the user types: the package's own tab
/// handling rewrites every tab in a file as spaces the moment it opens, and
/// its Tab key replaces a selection with spaces; neither is acceptable for a
/// file the user only wants to edit.
final class CodeEditorSurface extends StatefulWidget {
  const CodeEditorSurface({
    required this.store,
    required this.tab,
    this.autofocus = false,
    this.trailing = const <Widget>[],
    this.insertion,
    this.wrap = false,
    this.onWrapChanged,
    this.indent,
    this.onIndentChanged,
    this.notices = const <Widget>[],
    super.key,
  });

  /// Above this size highlighting is skipped. The editor measures the whole
  /// file on every change, which stops being usable for very large files.
  static const int highlightLimitChars = 150000;

  final EditorDocumentStore store;
  final TextTab tab;
  final bool autofocus;

  /// Tools pinned to the right of the toolbar above the code (dictation,
  /// save).
  final List<Widget> trailing;

  /// Receives the editor's insert-at-caret, for dictation.
  final EditorInsertion? insertion;

  /// Notices floating over the top of the code, below the toolbar.
  final List<Widget> notices;

  /// Whether long lines wrap instead of scrolling sideways.
  final bool wrap;
  final ValueChanged<bool>? onWrapChanged;

  /// The indentation the user chose in the toolbar, or null to use what the
  /// file itself shows.
  final IndentStyle? indent;
  final ValueChanged<IndentStyle?>? onIndentChanged;

  @override
  State<CodeEditorSurface> createState() => _CodeEditorSurfaceState();
}

final class _CodeEditorSurfaceState extends State<CodeEditorSurface> {
  /// Space above and below the code, and left of the text. The top and bottom
  /// scroll with the text, as in the markdown editor.
  static const double _verticalPadding = 16;
  static const double _textLeft = 8;
  static const double _textRight = 16;

  late final WorkspaceCodeController _controller;
  late final IndentStyle _detected;
  late final AutoClose _autoClose;
  late final PaddedViewportScrollController _scroll;
  final ScrollController _horizontal = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'code editor');
  final FocusNode _findFocus = FocusNode(debugLabel: 'code editor find');
  final FindModel _find = FindModel();
  final GlobalKey _fieldKey = GlobalKey();
  late final List<TextInputFormatter> _formatters;

  String _lastText = '';
  String _longestLine = '';
  final CursorAnnouncer _caret = CursorAnnouncer();

  TextTab get _tab => widget.tab;

  void _announcePosition() => _caret.announceNow(
    context,
    _controller.text,
    _controller.selection.isValid ? _controller.selection.extentOffset : 0,
  );

  /// A readable language name for the screen reader label.
  String get _languageName {
    final String lower = widget.tab.path.toLowerCase();
    final int dot = lower.lastIndexOf('.');
    final String extension = dot < 0 ? '' : lower.substring(dot + 1);
    return switch (extension) {
      'dart' => 'Dart',
      'js' || 'jsx' || 'mjs' || 'cjs' => 'JavaScript',
      'ts' || 'tsx' => 'TypeScript',
      'py' => 'Python',
      'java' => 'Java',
      'kt' || 'kts' => 'Kotlin',
      'swift' => 'Swift',
      'go' => 'Go',
      'rs' => 'Rust',
      'rb' => 'Ruby',
      'php' => 'PHP',
      'c' || 'h' || 'cc' || 'cpp' || 'cxx' || 'hpp' => 'C or C++',
      'cs' => 'C#',
      'css' => 'CSS',
      'json' => 'JSON',
      'sql' => 'SQL',
      'xml' || 'html' || 'htm' => 'HTML or XML',
      'yaml' || 'yml' => 'YAML',
      'sh' || 'bash' => trs('editor.language.shell', 'shell script'),
      _ => extension.isEmpty
          ? trs('editor.language.plain', 'plain text')
          : extension,
    };
  }

  @override
  void initState() {
    super.initState();
    final TextTab tab = widget.tab;
    final String extension = tab.path.toLowerCase().split('.').last;
    _detected = IndentStyle.detect(tab.text, path: tab.path);
    _autoClose = AutoClose.forPath(tab.path);
    _controller = WorkspaceCodeController(
      text: tab.text,
      language: languageForPath(tab.path),
      indent: widget.indent ?? _detected,
      indentAfterColon: const <String>{
        'py',
        'pyi',
        'pyw',
        'yaml',
        'yml',
      }.contains(extension),
    );
    final bool rawBreaks = !tab.crlf && tab.text.contains('\r');
    _formatters = <TextInputFormatter>[
      if (!rawBreaks) const NormalizeNewlinesFormatter(),
      if (!_autoClose.isEmpty) AutoCloseFormatter(_autoClose),
    ];
    final int length = _controller.text.length;
    if (tab.selection.isValid) {
      _controller.selection = TextSelection(
        baseOffset: tab.selection.baseOffset.clamp(0, length),
        extentOffset: tab.selection.extentOffset.clamp(0, length),
      );
    }
    _scroll = PaddedViewportScrollController(
      padding: 2 * _verticalPadding,
      initialScrollOffset: tab.scrollOffset,
    )..addListener(_rememberScroll);
    _lastText = _controller.text;
    _longestLine = _longest(_lastText);
    _controller.addListener(_onControllerChanged);
    _find.addListener(_onFindChanged);
    widget.insertion?.attach(this, _insertDictated);
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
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
  void dispose() {
    widget.insertion?.detach(this);
    _find.removeListener(_onFindChanged);
    _controller.removeListener(_onControllerChanged);
    _scroll.removeListener(_rememberScroll);
    if (_controller.selection.isValid) {
      widget.tab.selection = _controller.selection;
    }
    _find.dispose();
    _controller.dispose();
    _scroll.dispose();
    _horizontal.dispose();
    _caret.dispose();
    _focus.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CodeEditorSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.indent != widget.indent) {
      _controller.indent = widget.indent ?? _detected;
    }
    if (oldWidget.wrap != widget.wrap && !widget.wrap) {
      // The longest line is only followed while lines do not wrap.
      _longestLine = _longest(_controller.text);
    }
  }

  void _rememberScroll() {
    if (_scroll.hasClients) _tab.scrollOffset = _scroll.offset;
  }

  static String _longest(String text) {
    String longest = '';
    int from = 0;
    while (from <= text.length) {
      final int newline = text.indexOf('\n', from);
      final int end = newline < 0 ? text.length : newline;
      if (end - from > longest.length) longest = text.substring(from, end);
      if (newline < 0) break;
      from = newline + 1;
    }
    return longest;
  }

  void _onControllerChanged() {
    // Folded blocks are hidden from the visible text, so the full text is the
    // one that belongs in the file.
    widget.store.edited(
      widget.tab,
      _controller.fullText,
      _controller.selection,
    );
    final String text = _controller.text;
    if (_controller.selection.isValid && _focus.hasFocus) {
      _caret.caretMoved(context, text, _controller.selection.extentOffset);
    }
    if (identical(text, _lastText) || text == _lastText) return;
    _lastText = text;
    if (!widget.wrap) {
      final String longest = _longest(text);
      if (longest != _longestLine) setState(() => _longestLine = longest);
    }
    if (_find.visible) {
      final TextSelection selection = _controller.selection;
      _find.recompute(text, anchor: selection.isValid ? selection.start : 0);
    }
  }

  // ---------------------------------------------------------------------------
  // Editing
  // ---------------------------------------------------------------------------

  void _apply(TextEditingValue? edit) {
    _controller.apply(edit);
    _focus.requestFocus();
    final TextSelection selection = _controller.selection;
    if (selection.isValid) _reveal(selection.extentOffset);
  }

  void _insertDictated(String text) {
    final TextEditingValue value = insertDictatedText(_controller.value, text);
    _controller.value = value.copyWith(composing: TextRange.empty);
    _focus.requestFocus();
  }

  void _enter() {
    _controller.enter();
    _reveal(_controller.selection.extentOffset);
  }

  void _comment() {
    _controller.commentOutOrUncommentSelection();
    _focus.requestFocus();
  }

  void _indent() {
    _controller.indentSelection();
    _focus.requestFocus();
  }

  void _outdent() {
    _controller.outdentSelection();
    _focus.requestFocus();
  }

  void _undo() {
    _controller.historyController.undo();
    _focus.requestFocus();
  }

  void _redo() {
    _controller.historyController.redo();
    _focus.requestFocus();
  }

  void _move({required bool up}) =>
      _apply(CodeCommands.moveLines(_controller.value, up: up));

  void _copyLines({required bool up}) =>
      _apply(CodeCommands.copyLines(_controller.value, up: up));

  void _deleteLines() => _apply(CodeCommands.deleteLines(_controller.value));

  void _insertLine({required bool above}) => _apply(
    CodeCommands.insertLine(
      _controller.value,
      above: above,
      indent: _controller.indent,
      indentAfterColon: _controller.indentAfterColon,
    ),
  );

  void _selectLine() => _apply(CodeCommands.selectLine(_controller.value));

  void _foldCaret({required bool fold}) {
    final TextSelection selection = _controller.selection;
    if (!selection.isValid) return;
    final int shown = CodeCommands.lineNumberAt(
      _controller.text,
      selection.extentOffset,
    );
    final int line = _controller.code.hiddenLineRanges.recoverLineIndex(
      shown - 1,
    );
    if (fold) {
      _controller.foldAt(line);
    } else {
      _controller.unfoldAt(line);
    }
  }

  void _foldAll() {
    final Code code = _controller.code;
    // Outer blocks first: folding one hides the lines of the ones inside it.
    final List<int> lines = <int>[
      for (final FoldableBlock block in code.foldableBlocks) block.firstLine,
    ]..sort();
    for (final int line in lines) {
      _controller.foldAt(line);
    }
    _focus.requestFocus();
  }

  void _unfoldAll() {
    final List<int> lines = <int>[
      for (final FoldableBlock block in _controller.code.foldedBlocks)
        block.firstLine,
    ];
    for (final int line in lines) {
      _controller.unfoldAt(line);
    }
    _focus.requestFocus();
  }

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
    final LogicalKeyboardKey key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace) {
      final HardwareKeyboard pressed = HardwareKeyboard.instance;
      if (pressed.isControlPressed ||
          pressed.isAltPressed ||
          pressed.isMetaPressed ||
          _controller.value.composing.isValid) {
        return KeyEventResult.ignored;
      }
      final TextEditingValue? pair = _autoClose.afterBackspace(
        _controller.value,
      );
      if (pair == null) return KeyEventResult.ignored;
      _controller.apply(pair);
      return KeyEventResult.handled;
    }
    final bool enter =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (key != LogicalKeyboardKey.tab && !enter) return KeyEventResult.ignored;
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
      _enter();
    } else if (keyboard.isShiftPressed) {
      _outdent();
    } else {
      _controller.onTabKeyAction();
    }
    return KeyEventResult.handled;
  }

  // ---------------------------------------------------------------------------
  // Find and replace
  // ---------------------------------------------------------------------------

  void _onFindChanged() {
    _controller.setMatches(
      _find.visible ? _find.highlights : const <TextRange>[],
      _find.visible ? _find.highlightedCurrent : -1,
    );
    if (mounted) setState(() {});
  }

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

  Map<ShortcutActivator, VoidCallback> _bindings() {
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
      const SingleActivator(LogicalKeyboardKey.f3): _findNext,
      const SingleActivator(LogicalKeyboardKey.f3, shift: true): _findPrevious,
      mod(LogicalKeyboardKey.keyG): () => unawaited(_goToLine()),
      // Say "Line X, column Y of N lines" (Ctrl+Shift+G, Cmd+Shift+G).
      mod(LogicalKeyboardKey.keyG, shift: true): _announcePosition,
      mod(LogicalKeyboardKey.slash): _comment,
      mod(LogicalKeyboardKey.bracketRight): _indent,
      mod(LogicalKeyboardKey.bracketLeft): _outdent,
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
      mod(LogicalKeyboardKey.bracketLeft, shift: true): () =>
          _foldCaret(fold: true),
      mod(LogicalKeyboardKey.bracketRight, shift: true): () =>
          _foldCaret(fold: false),
      mod(LogicalKeyboardKey.keyZ): _undo,
      mod(LogicalKeyboardKey.keyY): _redo,
      mod(LogicalKeyboardKey.keyZ, shift: true): _redo,
      const SingleActivator(LogicalKeyboardKey.keyZ, alt: true): () =>
          widget.onWrapChanged?.call(!widget.wrap),
    };
  }

  TextStyle _codeStyle(Color color) => TextStyle(
    fontFamily: editorMonospaceFamily,
    fontFamilyFallback: editorMonospaceFallback,
    fontSize: 13,
    height: 1.45,
    color: color,
  );

  Widget _textField(ThemeData theme, TextStyle style) {
    return TextField(
      key: _fieldKey,
      controller: _controller,
      focusNode: _focus,
      scrollController: _scroll,
      clipBehavior: Clip.none,
      autofocus: widget.autofocus,
      contextMenuBuilder: appTextSelectionContextMenuBuilder,
      maxLines: null,
      // Selection boxes span the whole line.
      selectionHeightStyle: ui.BoxHeightStyle.max,
      expands: true,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      style: style,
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
        contentPadding: EdgeInsets.fromLTRB(
          _textLeft,
          _verticalPadding,
          _textRight,
          _verticalPadding,
        ),
        // The form theme is compact, and a compact field takes 8 px off its
        // padding; the scroll controller counts exactly the padding into the
        // viewport, so the field keeps standard density.
        visualDensity: VisualDensity.standard,
      ),
    );
  }

  /// The text field, wrapped to the editor's width or in a sideways scroll.
  Widget _editorArea(ThemeData theme, TextStyle style) {
    final Widget field = _textField(theme, style);
    if (widget.wrap) return field;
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
            // The longest line sets the width, the way the package does it:
            // an invisible, zero-height copy of it.
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 0),
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: _textLeft,
                        right: _textRight + 8,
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

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final Map<String, TextStyle> themeStyles = dark
        ? monokaiSublimeTheme
        : githubTheme;
    final TextStyle style = _codeStyle(
      themeStyles['root']?.color ?? theme.colorScheme.onSurface,
    );
    final Widget editor = Stack(
      children: <Widget>[
        Positioned.fill(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              CodeGutter(
                controller: _controller,
                scroll: _scroll,
                findEditable: () =>
                    findEditableTextState(_fieldKey.currentContext)
                        ?.renderEditable,
                style: style,
                onFoldCaret: _foldCaret,
              ),
              Expanded(child: _editorArea(theme, style)),
            ],
          ),
        ),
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
    );
    return CallbackShortcuts(
      bindings: _bindings(),
      child: Column(
        children: <Widget>[
          Padding(
            padding: editorToolbarPadding,
            child: SizedBox(
              width: double.infinity,
              child: CodeRibbon(
                wrap: widget.wrap,
                onWrapChanged: (bool value) =>
                    widget.onWrapChanged?.call(value),
                onFind: _openFind,
                onGoToLine: () => unawaited(_goToLine()),
                onComment: _comment,
                onIndent: _indent,
                onOutdent: _outdent,
                onMoveUp: () => _move(up: true),
                onMoveDown: () => _move(up: false),
                onDuplicate: () => _copyLines(up: false),
                onDeleteLine: _deleteLines,
                onFoldAll: _foldAll,
                onUnfoldAll: _unfoldAll,
                indent: _controller.indent,
                detectedIndent: _detected,
                indentChosen: widget.indent != null,
                onIndentChanged: (IndentStyle? style) =>
                    widget.onIndentChanged?.call(style),
                trailing: widget.trailing,
              ),
            ),
          ),
          Expanded(
            child: CodeTheme(
              data: CodeThemeData(styles: themeStyles),
              child: Theme(
                data: theme.copyWith(
                  inputDecorationTheme: const InputDecorationTheme(
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
                    filled: false,
                  ),
                  visualDensity: VisualDensity.standard,
                ),
                // ONE scrollbar, at the editor's right edge, from the top of
                // the editor to the bottom of the window, and the top and
                // bottom padding scrolls with the text. See
                // editor_scrolling.dart; never add a second Scrollbar around
                // the field, and keep the field's own off (NoScrollbarBehavior).
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: _onKey,
                  child: Semantics(
                    container: true,
                    label: context.tr(
                      'editor.code.label',
                      'Code editor, {name}, {language}',
                      args: <String, Object?>{
                        'name': widget.tab.name,
                        'language': _languageName,
                      },
                    ),
                    child: ClipRect(
                      child: Scrollbar(
                        key: const ValueKey<String>('code-editor-scrollbar'),
                        controller: _scroll,
                        // The text's own vertical scroll, sideways-scrolled or
                        // not (inside the sideways scroll it is one level down).
                        notificationPredicate: (ScrollNotification n) =>
                            n.metrics.axis == Axis.vertical,
                        child: ScrollConfiguration(
                          behavior: const NoScrollbarBehavior(),
                          child: editor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
