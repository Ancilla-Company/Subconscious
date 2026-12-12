import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../context/presentation/workspace_document_preview.dart';
import '../../context/presentation/workspace_image_preview.dart';
import '../../dashboard/controller/dashboard_controller.dart';
import '../controller/editor_document_store.dart';
import '../controller/editor_tab.dart';
import '../controller/file_gateway.dart';
import '../../voice/voice_controller.dart';
import 'code_editor_surface.dart';
import 'editor_announce.dart';
import 'editor_dictation.dart';
import 'file_tab_button.dart';
import 'indent_style.dart';
import 'markdown/markdown_ribbon.dart';
import 'recorded_changes_view.dart';
import 'source_editor.dart';

/// The main panel's file editor: a tab bar over the active file.
///
/// The tabs, their unsaved text and every rule about saving live in the
/// controller's [EditorDocumentStore]. This widget only shows them, so leaving
/// the Files view or closing the app never takes an edit with it.
final class WorkspaceFileEditor extends StatefulWidget {
  /// The editor for the dashboard's open files.
  WorkspaceFileEditor({required DashboardController controller, Key? key})
    : this.forStore(
        store: controller.documents,
        refresh: controller,
        repository: () => controller.repository,
        key: key,
      );

  /// An editor over any document store. [refresh] is rebuilt on as well, for
  /// state the store does not own, such as the engine connection.
  ///
  /// [repository] gives the connected engine, which dictation uses for its
  /// speech-to-text model. Without it the editor offers no dictation.
  const WorkspaceFileEditor.forStore({
    required this.store,
    this.refresh,
    this.repository,
    super.key,
  });

  final EditorDocumentStore store;
  final Listenable? refresh;
  final EngineRepository? Function()? repository;

  @override
  State<WorkspaceFileEditor> createState() => _WorkspaceFileEditorState();
}

enum _CloseChoice { save, discard, cancel }

final class _WorkspaceFileEditorState extends State<WorkspaceFileEditor> {
  final Map<String, MarkdownViewMode> _viewModes = <String, MarkdownViewMode>{};
  final Map<String, EditorInsertion> _insertions = <String, EditorInsertion>{};
  bool _focusEditorNext = false;
  EditorDictation? _dictation;

  /// Whether code files wrap long lines. One choice for every code file.
  bool _wrapCode = false;

  /// Whether plain text files wrap long lines.
  bool _wrapText = true;

  /// The indentation picked in the toolbar for a code tab, by tab key.
  final Map<String, IndentStyle> _indents = <String, IndentStyle>{};

  /// The tab a recording started in. Dictation never follows the user to
  /// another file, so leaving that tab drops the recording.
  String? _dictatingKey;

  EditorDocumentStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    final EngineRepository? Function()? repository = widget.repository;
    if (repository != null) {
      _dictation = EditorDictation(
        repository: repository,
        onMessage: (String message) {
          if (mounted) showAppSnack(context, message, isError: true);
        },
      );
      widget.refresh?.addListener(_refreshDictationModels);
      unawaited(_dictation!.refreshModels());
    }
  }

  @override
  void dispose() {
    widget.refresh?.removeListener(_refreshDictationModels);
    _dictation?.dispose();
    super.dispose();
  }

  void _refreshDictationModels() => unawaited(_dictation?.refreshModels());

  EditorInsertion _insertionFor(TextTab tab) =>
      _insertions.putIfAbsent(tab.key, EditorInsertion.new);

  Future<void> _toggleDictation(TextTab tab) async {
    final EditorDictation? dictation = _dictation;
    if (dictation == null) return;
    _dictatingKey = tab.key;
    await dictation.toggle(_insertionFor(tab));
  }

  /// Drops a recording that belongs to a tab that is no longer showing.
  void _dropStrayRecording(String activeKey) {
    final EditorDictation? dictation = _dictation;
    if (dictation == null || !dictation.isRecording) return;
    if (_dictatingKey == null || _dictatingKey == activeKey) return;
    _dictatingKey = null;
    unawaited(dictation.cancel());
  }

  Future<void> _save(TextTab tab) async {
    final bool saved = await _store.save(tab);
    if (!mounted) return;
    announceToScreenReader(
      context,
      saved
          ? context.tr(
              'editor.save.saved',
              'Saved {name}',
              args: <String, Object?>{'name': tab.name},
            )
          : tab.saveError == null
          ? context.tr(
              'editor.save.failed',
              "Couldn't save {name}",
              args: <String, Object?>{'name': tab.name},
            )
          : context.tr(
              'editor.save.failedWithReason',
              "Couldn't save {name}: {reason}",
              args: <String, Object?>{
                'name': tab.name,
                'reason': describeEditorError(context, tab.saveError!),
              },
            ),
    );
  }

  void _selectTab(EditorTab tab) {
    if (tab.key == _store.activeKey) return;
    _focusEditorNext = true;
    _store.activate(tab.key);
  }

  /// Activates the tab after (or before) the active one, wrapping around.
  void _stepTab({required bool forward}) {
    final List<EditorTab> tabs = _store.tabs;
    if (tabs.length < 2) return;
    final int at = tabs.indexWhere((EditorTab t) => t.key == _store.activeKey);
    final int next = (at + (forward ? 1 : -1) + tabs.length) % tabs.length;
    _selectTab(tabs[next]);
  }

  Future<void> _closeTab(EditorTab tab) async {
    if (tab is TextTab && tab.isDirty) {
      final _CloseChoice? choice = await showAppDialog<_CloseChoice>(
        context: context,
        builder: (BuildContext context) => AppDialog(
          title: context.tr(
            'editor.closeDirty.title',
            'Save changes to {name}?',
            args: <String, Object?>{'name': tab.name},
          ),
          content: Text(
            context.tr(
              'editor.closeDirty.body',
              'If you do not save, the changes you made to this file are lost.',
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, _CloseChoice.cancel),
              child: Text(context.tr('editor.closeDirty.cancel', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, _CloseChoice.discard),
              child: Text(context.tr('editor.closeDirty.discard', "Don't save")),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, _CloseChoice.save),
              child: Text(context.tr('editor.closeDirty.save', 'Save')),
            ),
          ],
        ),
      );
      if (choice == null || choice == _CloseChoice.cancel || !mounted) return;
      if (choice == _CloseChoice.save) {
        final bool saved = await _store.save(tab);
        // A failed save keeps the tab open so the problem is visible.
        if (!saved || !mounted) return;
      }
    }
    _viewModes.remove(tab.key);
    _insertions.remove(tab.key);
    _indents.remove(tab.key);
    _store.close(tab);
  }

  @override
  Widget build(BuildContext context) {
    final EditorDocumentStore store = _store;
    final Listenable? refresh = widget.refresh;
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[store, ?refresh, ?_dictation]),
      builder: (BuildContext context, Widget? child) {
        final ColorScheme colors = Theme.of(context).colorScheme;
        final EditorTab? active = store.active;
        if (active == null) {
          if (store.isRestoring || store.isOpening) {
            return ColoredBox(
              color: colors.surface,
              child: const Center(
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          return ColoredBox(
            color: colors.surface,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      context.tr('editor.empty.title', 'Main panel'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.tr(
                        'editor.empty.body',
                        'Select a file from the context panel to open it here.',
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final bool autofocus = _focusEditorNext;
        _focusEditorNext = false;
        if (_dictation?.isRecording ?? false) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _dropStrayRecording(active.key);
          });
        }
        final SingleActivator save = SingleActivator(
          LogicalKeyboardKey.keyS,
          control: !usesCommandKey,
          meta: usesCommandKey,
        );
        return AppFormTheme(
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              save: () {
                final EditorTab? tab = store.active;
                if (tab is TextTab && tab.isDirty) unawaited(_save(tab));
              },
              // Ctrl+Tab and Ctrl+PageDown: next tab. With Shift (Tab) or
              // Ctrl+PageUp: previous tab. Ctrl+W (Cmd+W on macOS): close.
              const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
                  _stepTab(forward: true),
              const SingleActivator(
                LogicalKeyboardKey.tab,
                control: true,
                shift: true,
              ): () =>
                  _stepTab(forward: false),
              const SingleActivator(LogicalKeyboardKey.pageDown, control: true):
                  () => _stepTab(forward: true),
              const SingleActivator(LogicalKeyboardKey.pageUp, control: true):
                  () => _stepTab(forward: false),
              SingleActivator(
                LogicalKeyboardKey.keyW,
                control: !usesCommandKey,
                meta: usesCommandKey,
              ): () {
                final EditorTab? tab = store.active;
                if (tab != null) unawaited(_closeTab(tab));
              },
            },
            child: ColoredBox(
              color: colors.surface,
              child: Column(
                children: <Widget>[
                  _tabBar(context, store, active),
                  Expanded(child: _body(context, active, autofocus)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _tabBar(
    BuildContext context,
    EditorDocumentStore store,
    EditorTab active,
  ) {
    // The toolbar below sits 8 px under the tabs (editorToolbarPadding), so
    // the row has its 8 px of space above the tabs and none below.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: SizedBox(
        height: 32,
        // Left and Right move focus along the strip (roving focus).
        child: Semantics(
          container: true,
          label: context.tr('editor.tabs.openFiles', 'Open files'),
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  FocusScope.of(
                    context,
                  ).focusInDirection(TraversalDirection.left),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  FocusScope.of(
                    context,
                  ).focusInDirection(TraversalDirection.right),
            },
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (final EditorTab tab in store.tabs)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FileTabButton(
                        label: tab.name,
                        selected: tab.key == store.activeKey,
                        dirty: tab is TextTab && tab.isDirty,
                        warning: tab is TextTab && tab.hasExternalChange,
                        onTap: () => _selectTab(tab),
                        onClose: () => unawaited(_closeTab(tab)),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The tools at the right of the editor toolbar: dictation (when the engine
  /// has a speech-to-text model) beside save. [editable] is false while a
  /// markdown file shows only its preview.
  List<Widget> _toolbarTools(
    BuildContext context,
    TextTab text, {
    required bool editable,
  }) {
    final bool connected = _store.gateway.isAvailable;
    final bool canSave = text.isDirty && !text.isSaving && connected;
    final EditorDictation? dictation = _dictation;
    // The microphone is always there, so the feature can be found; it is
    // greyed out until the engine has a speech-to-text model.
    final bool dictationOffered = dictation != null;
    final bool dictationReady = dictation?.available ?? false;
    final bool transcribing = dictation?.state == DictationState.transcribing;
    final bool recording = dictation?.isRecording ?? false;
    return <Widget>[
      if (dictationOffered) ...<Widget>[
        AppIconButton(
          tooltip: recording
              ? context.tr(
                  'editor.dictation.stop',
                  'Stop dictating and insert the text',
                )
              : transcribing
              ? context.tr('editor.dictation.transcribing', 'Transcribing…')
              : !dictationReady
              ? context.tr(
                  'editor.dictation.configure',
                  'Configure an audio or transcription model to enable '
                      'dictation',
                )
              : context.tr('editor.dictation.start', 'Dictate into this file'),
          icon: FluentIcons.mic_20_regular,
          selectedIcon: FluentIcons.stop_20_regular,
          selected: recording,
          busy: transcribing,
          onPressed: (dictationReady || recording) &&
                  (editable || recording) &&
                  !transcribing
              ? () => unawaited(_toggleDictation(text))
              : null,
        ),
        const AppToolbarDivider(),
      ],
      AppIconButton(
        tooltip: connected
            ? context.tr(
                'editor.save.tooltip',
                'Save ({mod}S)',
                args: <String, Object?>{'mod': shortcutPrefix},
              )
            : context.tr(
                'editor.save.offline',
                'Not connected to the engine. Your changes are kept as a '
                    'draft.',
              ),
        icon: FluentIcons.save_20_regular,
        busy: text.isSaving,
        onPressed: canSave ? () => unawaited(_save(text)) : null,
      ),
    ];
  }

  List<Widget> _banners(BuildContext context, TextTab tab) {
    final List<Widget> banners = <Widget>[];
    switch (tab.external) {
      case ExternalChange.changed:
        banners.add(
          _EditorBanner(
            tone: _BannerTone.warning,
            message: tab.recoveredFromDraft
                ? context.tr(
                    'editor.banner.changedRecovered',
                    'Your unsaved changes were recovered, but the file on disk '
                        'has changed since. Choose which version to keep.',
                  )
                : context.tr(
                    'editor.banner.changed',
                    'This file changed on disk while you were editing it. '
                        'Choose which version to keep.',
                  ),
            actions: <Widget>[
              TextButton(
                onPressed: () => unawaited(_store.reloadFromDisk(tab)),
                child: Text(context.tr('editor.banner.loadFromDisk', 'Load from disk')),
              ),
              TextButton(
                onPressed: tab.isSaving
                    ? null
                    : () => unawaited(_store.overwriteDisk(tab)),
                child: Text(
                  context.tr('editor.banner.overwrite', 'Overwrite with mine'),
                ),
              ),
            ],
          ),
        );
      case ExternalChange.deleted:
        banners.add(
          _EditorBanner(
            tone: _BannerTone.warning,
            message: context.tr(
              'editor.banner.deleted',
              'This file was deleted or moved on disk. Your text is still '
                  'here. Save to create the file again.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: tab.isSaving ? null : () => unawaited(_save(tab)),
                child: Text(context.tr('editor.banner.recreate', 'Save to recreate')),
              ),
            ],
          ),
        );
      case ExternalChange.none:
        break;
    }
    final Object? saveError = tab.saveError;
    if (saveError != null) {
      banners.add(
        _EditorBanner(
          tone: _BannerTone.error,
          message: context.tr(
            'editor.banner.saveFailed',
            "Couldn't save: {reason}",
            args: <String, Object?>{
              'reason': describeEditorError(context, saveError),
            },
          ),
          actions: <Widget>[
            TextButton(
              onPressed: tab.isSaving ? null : () => unawaited(_save(tab)),
              child: Text(context.tr('editor.banner.tryAgain', 'Try again')),
            ),
          ],
        ),
      );
    }
    if (tab.recoveredFromDraft && tab.external == ExternalChange.none) {
      banners.add(
        _EditorBanner(
          tone: _BannerTone.info,
          message: context.tr(
            'editor.banner.restored',
            'Restored your unsaved changes from last time.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => _store.acknowledgeRecovery(tab),
              child: Text(context.tr('editor.banner.dismiss', 'Dismiss')),
            ),
          ],
        ),
      );
    }
    final bool largeForKind = switch (tab.kind) {
      EditorKind.markdown => tab.isLarge,
      EditorKind.code =>
        tab.text.length > CodeEditorSurface.highlightLimitChars,
      EditorKind.plainText => false,
    };
    if (largeForKind) {
      banners.add(
        _EditorBanner(
          tone: _BannerTone.info,
          message: context.tr(
            'editor.banner.largeFile',
            'Large file: styling is turned off to keep typing responsive.',
          ),
        ),
      );
    }
    return banners;
  }

  Widget _body(BuildContext context, EditorTab tab, bool autofocus) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    if (_store.changesShownFor(tab) case final FileChange change) {
      return RecordedChangesView(
        key: ValueKey<String>('changes:${tab.key}'),
        change: change,
        title: tab.name,
        onClose: () {
          _focusEditorNext = true;
          _store.closeChanges(tab);
        },
      );
    }
    if (tab is PreviewTab) {
      if (tab.isDocument) {
        return WorkspaceDocumentPreview(
          key: ValueKey<String>(tab.key),
          bytes: tab.bytes,
          kind: tab.kind.name,
        );
      }
      return Padding(
        padding: const EdgeInsets.all(12),
        child: ClipRRect(
          borderRadius: AppRadii.standard,
          child: ColoredBox(
            color: colors.surfaceContainerLowest,
            child: WorkspaceImagePreview(bytes: tab.bytes, isSvg: tab.isSvg),
          ),
        ),
      );
    }
    final TextTab text = tab as TextTab;
    // A new key whenever the text is replaced from outside the editor makes
    // the text field start over from the new content.
    final Key key = ValueKey<String>('${text.key}#${text.revision}');
    final EditorInsertion insertion = _insertionFor(text);
    final MarkdownViewMode viewMode =
        _viewModes[text.key] ?? MarkdownViewMode.edit;
    final bool editable =
        text.kind != EditorKind.markdown ||
        viewMode != MarkdownViewMode.preview;
    final List<Widget> tools = _toolbarTools(context, text, editable: editable);
    final List<Widget> notices = _banners(context, text);
    switch (text.kind) {
      case EditorKind.markdown:
        return SourceEditor(
          key: key,
          store: _store,
          tab: text,
          markdown: true,
          viewMode: viewMode,
          onViewModeChanged: (MarkdownViewMode mode) =>
              setState(() => _viewModes[text.key] = mode),
          autofocus: autofocus,
          trailing: tools,
          notices: notices,
          insertion: insertion,
        );
      case EditorKind.plainText:
        return SourceEditor(
          key: key,
          store: _store,
          tab: text,
          markdown: false,
          autofocus: autofocus,
          trailing: tools,
          notices: notices,
          insertion: insertion,
          wrap: _wrapText,
          onWrapChanged: (bool wrap) => setState(() => _wrapText = wrap),
        );
      case EditorKind.code:
        if (text.text.length > CodeEditorSurface.highlightLimitChars) {
          return SourceEditor(
            key: key,
            store: _store,
            tab: text,
            markdown: false,
            autofocus: autofocus,
            trailing: tools,
            notices: notices,
            insertion: insertion,
            wrap: _wrapCode,
            onWrapChanged: (bool wrap) => setState(() => _wrapCode = wrap),
          );
        }
        return CodeEditorSurface(
          key: key,
          store: _store,
          tab: text,
          autofocus: autofocus,
          trailing: tools,
          notices: notices,
          insertion: insertion,
          wrap: _wrapCode,
          onWrapChanged: (bool wrap) => setState(() => _wrapCode = wrap),
          indent: _indents[text.key],
          onIndentChanged: (IndentStyle? style) => setState(() {
            if (style == null) {
              _indents.remove(text.key);
            } else {
              _indents[text.key] = style;
            }
          }),
        );
    }
  }
}

/// A plain-language description of a file operation failure.
String describeEditorError(BuildContext context, Object error) {
  if (error is EngineApiException) {
    return error.engineMessage ??
        context.tr(
          'editor.error.engineStatus',
          'The engine answered with {status}.',
          args: <String, Object?>{'status': error.statusCode},
        );
  }
  if (error is TimeoutException) {
    return context.tr(
      'editor.error.timeout',
      'The engine took too long to answer.',
    );
  }
  if (error is FileUnavailableException) {
    return error.message == FileUnavailableException.defaultMessage
        ? context.tr(
            'editor.error.unavailable',
            'The Subconscious engine is not connected.',
          )
        : error.message;
  }
  if (error is StateError) return error.message;
  return '$error';
}

enum _BannerTone { info, warning, error }

final class _EditorBanner extends StatelessWidget {
  const _EditorBanner({
    required this.tone,
    required this.message,
    this.actions = const <Widget>[],
  });

  final _BannerTone tone;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    // A notice floats over the file, below the toolbar, like the find bar: it
    // does not push the text down. The 8 px under it is the gap to whatever
    // floats below it.
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      // A live region: a file changing on disk or a failed save is spoken
      // when the notice appears.
      child: Semantics(
        liveRegion: tone != _BannerTone.info,
        container: true,
        child: Material(
          elevation: 4,
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: AppRadii.standard,
          clipBehavior: Clip.antiAlias,
          child: AppBanner(
            tone: switch (tone) {
              _BannerTone.info => AppBannerTone.info,
              _BannerTone.warning => AppBannerTone.warning,
              _BannerTone.error => AppBannerTone.error,
            },
            message: message,
            actions: actions,
          ),
        ),
      ),
    );
  }
}
