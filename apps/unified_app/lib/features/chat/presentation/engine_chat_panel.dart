import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../editor/presentation/markdown/markdown_preview.dart';
import '../../editor/presentation/markdown/streaming_markdown.dart';
import '../../hive/executor_selection.dart';
import '../../tools/presentation/tool_policy_list.dart';
import '../../voice/dictation_shortcut.dart';
import '../../voice/earcons.dart';
import '../../voice/voice_controller.dart';
import '../attachment_policy.dart';
import '../clipboard_image.dart';
import '../input_mode_visuals.dart';
import '../engine_llm_provider.dart';
import 'chat_search_bar.dart';
import 'executor_widgets.dart';
import 'tool_activity_tile.dart';

typedef MaterializeThreadDraftCallback = Future<EngineLlmProvider> Function(
  String firstMessage,
);
typedef UpdateThreadDraftCallback = void Function({
  String? title,
  String? toolsConfig,
});
typedef UpdateThreadCallback = Future<void> Function({
  required ThreadInfo thread,
  String? title,
  String? defaultModelId,
  String? toolsConfig,
  required bool clearToolsConfig,
});

/// A user-facing sentence for a chat failure: drops the `Bad state: ` /
/// `Exception: ` prefixes Dart adds to [StateError] / [Exception] strings.
String describeChatError(Object error) {
  final String text = error is StateError ? error.message.toString() : '$error';
  return text
      .replaceFirst(RegExp(r'^(Bad state|Exception|Error): '), '')
      .trim();
}

final class EngineChatPanel extends StatefulWidget {
  const EngineChatPanel({
    required this.provider,
    required this.isComposerEnabled,
    this.minTouchTarget,
    this.onOpenDevices,
    this.errorMessage,
    this.workspace,
    this.activeFile,
    this.thread,
    this.onCreateThread,
    this.onMaterializeThreadDraft,
    this.onUpdateThreadDraft,
    this.onUpdateThread,
    this.onRefreshActiveFile,
    this.toolApproval,
    this.onToolApproval,
    this.onToolApprovalAlways,
    this.siteAccessOrigin,
    this.onAllowSiteAccess,
    this.onDeclineSiteAccess,
    this.oauth,
    this.onOAuthOpen,
    this.onOAuthPaste,
    this.onOAuthCancel,
    this.oauthError,
    this.credential,
    this.credentialLogo,
    this.onCredentialSubmit,
    this.onCredentialCancel,
    this.credentialError,
    this.isSubmittingCredential = false,
    this.title,
    this.draftToolsConfig,
    this.executors,
    this.greetingName,
    this.agents = const <AgentInfo>[],
    this.threadsListBuilder,
    this.threadsListVisible = false,
    this.onToggleThreadsList,
    this.voiceControllerFactory,
    this.onShowToolChanges,
    super.key,
  });

  /// Opens the file a tool call edited and shows that call's recorded change
  /// in the editor; false when it cannot (see [ToolActivityTile]).
  final Future<bool> Function(FileChange change)? onShowToolChanges;

  /// Builds the panel's voice controller; tests pass one with a fake
  /// microphone. Null uses the real microphone and speaker.
  @visibleForTesting
  final VoiceController Function(EngineRepository Function() repository)?
  voiceControllerFactory;

  /// Builds the thread list given the edge inset to line its header, search
  /// field and list up with this panel's own header, rather than this panel
  /// wrapping a pre-built widget in its own padding (which would also inset
  /// the list's scrollbar away from the panel's true edge). While
  /// [threadsListVisible] it takes the place of the conversation; null hides
  /// the header's threads button.
  final Widget Function(double edgePadding)? threadsListBuilder;
  final bool threadsListVisible;
  final VoidCallback? onToggleThreadsList;

  /// Who the empty thread greets by name; null shows a plain prompt.
  final String? greetingName;

  /// The agents available to this chat, for `@mention` suggestions in the
  /// composer and for resolving a message's author chip to a name. Empty
  /// disables both (no suggestions, author chips fall back to the uuid).
  final List<AgentInfo> agents;

  /// Where tasks can run. When null (no hive) the picker is not shown.
  final ExecutorDirectory? executors;
  final EngineLlmProvider provider;
  final bool isComposerEnabled;

  /// Raises the tappable size of the panel's icon buttons (mobile passes 48).
  final double? minTouchTarget;

  /// When set and the composer is disabled, a notice offers this shortcut to
  /// the Account/Devices page.
  final VoidCallback? onOpenDevices;

  /// A load/connection failure shown in a popup above the composer. The
  /// composer itself stays on screen and never gives way to an error.
  final Object? errorMessage;
  final Workspace? workspace;
  final ChatFileReference? activeFile;
  final ThreadInfo? thread;
  final VoidCallback? onCreateThread;
  final MaterializeThreadDraftCallback? onMaterializeThreadDraft;
  final UpdateThreadDraftCallback? onUpdateThreadDraft;
  final UpdateThreadCallback? onUpdateThread;
  final Future<void> Function()? onRefreshActiveFile;
  final ToolApprovalRequest? toolApproval;
  final ValueChanged<bool>? onToolApproval;

  /// Approves the pending tool call and always allows that tool in the workspace.
  /// The card offers it only when the engine says it can remember the choice.
  final VoidCallback? onToolApprovalAlways;

  /// A site the browser extension needs the user to allow before a browser
  /// tool can act on it. The browser only grants access from a click, so the
  /// panel asks here instead of the tool failing.
  final String? siteAccessOrigin;
  final VoidCallback? onAllowSiteAccess;
  final VoidCallback? onDeclineSiteAccess;

  /// A tool sign-in waiting on the user, shown above any approval card.
  final OAuthAuthorization? oauth;
  final VoidCallback? onOAuthOpen;
  final ValueChanged<String>? onOAuthPaste;
  final VoidCallback? onOAuthCancel;
  final String? oauthError;

  /// A credential form the assistant asked for (an API key, token or password). The value goes
  /// to the engine over REST through [onCredentialSubmit] and is never sent as a chat message.
  final CredentialRequest? credential;
  final ImageProvider? credentialLogo;
  final void Function(String secret, String? username)? onCredentialSubmit;
  final VoidCallback? onCredentialCancel;
  final String? credentialError;
  final bool isSubmittingCredential;
  final String? title;
  final String? draftToolsConfig;

  @override
  State<EngineChatPanel> createState() => _EngineChatPanelState();
}

final class _EngineChatPanelState extends State<EngineChatPanel>
    implements DictationShortcutTarget {
  // ---- the dictation shortcut (desktop: Ctrl+Shift+Space) -----------------

  @override
  bool get canStartDictation =>
      mounted &&
      widget.isComposerEnabled &&
      _voice.canDictate &&
      _voice.realtime == RealtimeState.off &&
      _voice.dictation == DictationState.idle &&
      _voiceStart == null;

  @override
  bool get isDictating =>
      _voice.dictation == DictationState.recording || _voiceStart != null;

  @override
  void startDictation() => _startVoiceMessage();

  @override
  void finishDictation() => unawaited(_sendVoiceMessage());

  late final TextEditingController _composer;
  late final VoiceController _voice;
  final FocusNode _composerFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  /// Splits the conversation into two slivers around this entry, so older
  /// pages loaded above it grow upward without moving what is on screen. It
  /// is the first stored message shown when the thread opened (or the search
  /// hit that was opened).
  final Key _centerKey = UniqueKey();
  String? _anchorId;

  /// Whether the view follows the newest message. True while the user is at
  /// the bottom; scrolling up (wheel, drag, scrollbar) turns it off so a
  /// reply that is still streaming never pulls the user back, and reaching
  /// the bottom again (or the jump button) turns it back on.
  bool _stickToBottom = true;
  bool _autoScrolling = false;
  final ValueNotifier<bool> _atBottom = ValueNotifier<bool>(true);
  bool _wasOverlay = false;
  bool _searchOpen = false;
  List<ModelInfo> _models = const <ModelInfo>[];
  List<WorkspaceFileMatch> _fileSuggestions = const <WorkspaceFileMatch>[];
  List<ChatAttachment> _attachments = const <ChatAttachment>[];
  MediaLimits _limits = const MediaLimits();
  bool _isAttaching = false;
  _TagQuery? _tagQuery;
  Timer? _tagSearchDebounce;
  int _tagSearchVersion = 0;

  /// Open `@mention` query and the agents matching it, mirroring the `#file`
  /// tag state above. Filtered from [EngineChatPanel.agents] with no network
  /// call, so there is no debounce.
  _TagQuery? _mentionQuery;
  List<AgentInfo> _agentSuggestions = const <AgentInfo>[];
  String? _workspaceDefaultModelId;
  bool _isStarting = false;
  bool _isUpdatingModel = false;
  bool _showThreadSettings = false;
  int _modelLoadVersion = 0;
  int _modelUpdateVersion = 0;
  int _workspaceDefaultLoadVersion = 0;

  @override
  void initState() {
    super.initState();
    _composer = _ComposerTextController()..addListener(_onComposerChanged);
    unawaited(_loadMediaLimits());
    final VoiceController Function(EngineRepository Function()) makeVoice =
        widget.voiceControllerFactory ??
        (EngineRepository Function() repository) => VoiceController(
          repository: repository,
          // A rising sound when dictation starts, a falling one when it stops.
          earcons: ToneEarcons(),
        );
    _voice = makeVoice(() => widget.provider.engine)
      ..onError = (String message) {
        if (mounted) _showErrorToast(context, message);
      }
      ..addListener(_onVoiceChanged);
    DictationShortcut.register(this);
    _workspaceDefaultModelId = _normalizedModelId(
      widget.workspace?.defaultModelId,
    );
    if (widget.provider.modelId == null && _workspaceDefaultModelId != null) {
      widget.provider.modelId = _workspaceDefaultModelId;
    }
    widget.provider.addListener(_onProviderChanged);
    if (_workspaceDefaultModelId == null && widget.workspace != null) {
      unawaited(_loadWorkspaceDefaultModel());
    }
    if (widget.isComposerEnabled) unawaited(_loadModels());
    _bindExecutors();
    _scheduleScrollToBottom();
    // A turn that failed while another thread was open reports here.
    final Object? missed = widget.provider.lastError;
    if (missed != null && !widget.provider.isBusy) {
      widget.provider.lastError = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted)
          _showErrorToast(
            context,
            context.tr(
              'chat.error.send',
              "Couldn't send the message: {error}",
              args: <String, Object?>{'error': missed},
            ),
          );
      });
    }
  }

  /// Applies the stored per thread executor choice and name lookup.
  void _bindExecutors() {
    final ExecutorDirectory? directory = widget.executors;
    if (directory == null) return;
    final EngineLlmProvider provider = widget.provider;
    provider.nodeNameOf = directory.nameOf;
    final String? thread = provider.threadUuid;
    if (thread == null) return;
    unawaited(provider.refreshTaskInfo());
    unawaited(() async {
      final String? stored = await directory.loadSelection(thread);
      if (stored != null && identical(provider, widget.provider)) {
        _applyStoredExecutor(provider, stored);
      }
    }());
  }

  /// A stored selection is an engine node id. Older versions also stored a
  /// connected client (a `client:` prefix); clients are no longer chosen, so those
  /// are ignored.
  void _applyStoredExecutor(EngineLlmProvider provider, String stored) {
    if (stored.startsWith('client:')) return;
    provider.selectExecutor(stored);
  }

  void _selectExecutor(ExecutorOption? option) {
    final ExecutorDirectory? directory = widget.executors;
    final EngineLlmProvider provider = widget.provider;
    if (option == null || option.isHome) {
      provider.selectExecutor(null);
    } else {
      provider.selectExecutor(option.nodeId);
    }
    final String? thread = provider.threadUuid;
    if (directory != null && thread != null) {
      unawaited(
        directory.saveSelection(
          thread,
          option == null || option.isHome ? null : option.selectionKey,
        ),
      );
    }
  }

  @override
  void didUpdateWidget(covariant EngineChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspace?.uuid != widget.workspace?.uuid) {
      _tagSearchVersion++;
      _tagSearchDebounce?.cancel();
      _clearComposerContext();
      _tagQuery = null;
      _fileSuggestions = const <WorkspaceFileMatch>[];
      _mentionQuery = null;
      _agentSuggestions = const <AgentInfo>[];
      _discardUploads(_attachments);
      _attachments = const <ChatAttachment>[];
    }
    if (oldWidget.workspace?.uuid != widget.workspace?.uuid ||
        oldWidget.workspace?.defaultModelId !=
            widget.workspace?.defaultModelId) {
      _workspaceDefaultLoadVersion++;
      _workspaceDefaultModelId = _normalizedModelId(
        widget.workspace?.defaultModelId,
      );
      if (widget.provider.modelId == null && _workspaceDefaultModelId != null) {
        widget.provider.modelId = _workspaceDefaultModelId;
      }
      if (_workspaceDefaultModelId == null && widget.workspace != null) {
        unawaited(_loadWorkspaceDefaultModel());
      }
    }
    if (oldWidget.provider != widget.provider) {
      _modelUpdateVersion++;
      oldWidget.provider.removeListener(_onProviderChanged);
      widget.provider.addListener(_onProviderChanged);
      if (widget.provider.modelId == null && _workspaceDefaultModelId != null) {
        widget.provider.modelId = _workspaceDefaultModelId;
      }
      _models = const <ModelInfo>[];
      _isUpdatingModel = false;
      if (widget.isComposerEnabled) unawaited(_loadModels());
      _bindExecutors();
      // A different thread: its own anchor, and open at the newest message.
      _anchorId = null;
      _searchOpen = false;
      _jumpToAnchor = false;
      _scheduleScrollToBottom(force: true);
      return;
    }
    if (!oldWidget.isComposerEnabled && widget.isComposerEnabled) {
      unawaited(_loadModels());
    }
  }

  Future<void> _loadModels() async {
    final int version = ++_modelLoadVersion;
    try {
      final List<ModelInfo> loaded = await widget.provider.engine.listModels();
      if (!mounted || version != _modelLoadVersion) return;
      setState(() => _models = loaded);
      _voice.models = loaded;
    } on Object catch (error) {
      if (!mounted || version != _modelLoadVersion) return;
      _showErrorToast(
        context,
        context.tr(
          'chat.error.loadModels',
          "Couldn't load models: {error}",
          args: <String, Object?>{'error': error},
        ),
      );
    }
  }

  Future<void> _loadWorkspaceDefaultModel() async {
    final Workspace? workspace = widget.workspace;
    if (workspace == null) return;
    final int version = ++_workspaceDefaultLoadVersion;
    try {
      final Workspace refreshed = await widget.provider.engine.rest
          .getWorkspace(workspace.uuid);
      final String? modelId = _normalizedModelId(refreshed.defaultModelId);
      if (!mounted ||
          version != _workspaceDefaultLoadVersion ||
          widget.workspace?.uuid != workspace.uuid ||
          modelId == null) {
        return;
      }
      setState(() => _workspaceDefaultModelId = modelId);
      if (widget.provider.modelId == null) {
        widget.provider.selectModel(modelId);
      }
    } on Object {
      // Keep the picker usable if the workspace refresh is unavailable.
    }
  }

  Future<void> _selectModel(String modelId) async {
    if (_isUpdatingModel || modelId.isEmpty) return;
    final EngineLlmProvider provider = widget.provider;
    final String? previousModelId = provider.modelId;
    if (previousModelId == modelId) return;

    final ThreadInfo? thread = widget.thread;
    final UpdateThreadCallback? update = widget.onUpdateThread;
    provider.selectModel(modelId);
    if (thread == null || update == null) return;

    final int version = ++_modelUpdateVersion;
    setState(() => _isUpdatingModel = true);
    try {
      await update(
        thread: thread,
        defaultModelId: modelId,
        clearToolsConfig: false,
      );
    } on Object catch (error) {
      if (!mounted ||
          version != _modelUpdateVersion ||
          !identical(widget.provider, provider) ||
          widget.thread?.uuid != thread.uuid) {
        return;
      }
      provider.selectModel(previousModelId);
      _showErrorToast(
        context,
        context.tr(
          'chat.error.updateModel',
          "Couldn't update the model: {error}",
          args: <String, Object?>{'error': error},
        ),
      );
    } finally {
      if (mounted && version == _modelUpdateVersion) {
        setState(() => _isUpdatingModel = false);
      }
    }
  }

  void _onVoiceChanged() {
    if (mounted) setState(() {});
  }

  /// The microphone opening for a voice message. Starting can wait on a
  /// permission prompt, so a quick press-and-release waits for it before
  /// stopping instead of leaving the microphone running.
  Future<void>? _voiceStart;

  /// Starts recording a voice message.
  void _startVoiceMessage() {
    if (_voice.dictation != DictationState.idle || _voiceStart != null) return;
    _voiceStart = _voice.startDictation().whenComplete(
      () => _voiceStart = null,
    );
  }

  /// Stops recording, transcribes it and sends the transcript as the message.
  /// Anything already typed in the composer goes first, so nothing is lost.
  Future<void> _sendVoiceMessage() async {
    await _voiceStart;
    final String? text = await _voice.finishDictation();
    if (text == null || text.trim().isEmpty || !mounted) return;
    final String typed = _composer.text.trimRight();
    final String message = typed.isEmpty
        ? text.trim()
        : '$typed ${text.trim()}';
    _composer.value = TextEditingValue(
      text: message,
      selection: TextSelection.collapsed(offset: message.length),
    );
    await _send();
  }

  /// A tap on the microphone: the first starts recording, the next sends it.
  Future<void> _toggleVoiceMessage() async {
    if (_voice.dictation == DictationState.recording) {
      await _sendVoiceMessage();
    } else {
      _startVoiceMessage();
    }
  }

  /// A hold that ended without a release on the button (dragged away, or the
  /// gesture was taken over): the recording is dropped, not sent.
  Future<void> _cancelVoiceMessage() async {
    await _voiceStart;
    await _voice.cancelDictation();
  }

  /// Starts or ends a realtime voice conversation in this thread.
  Future<void> _toggleRealtime() async {
    if (_voice.realtime != RealtimeState.off) {
      await _voice.stopRealtime();
      return;
    }
    try {
      EngineLlmProvider provider = widget.provider;
      if (widget.thread == null) {
        final MaterializeThreadDraftCallback? materialize =
            widget.onMaterializeThreadDraft;
        if (materialize == null) {
          throw StateError(
            trs(
              'chat.error.draftThread',
              'The draft thread cannot be created.',
            ),
          );
        }
        provider = await materialize('Voice conversation');
      }
      final String? thread = provider.threadUuid;
      if (thread == null) {
        throw StateError(
          trs('chat.error.threadNotReady', 'The thread is not ready.'),
        );
      }
      await _voice.startRealtime(
        threadUuid: thread,
        agentModelId: provider.modelId,
      );
    } on Object catch (error) {
      if (mounted) {
        _showErrorToast(
          context,
          context.tr(
            'chat.error.startVoice',
            "Couldn't start voice: {error}",
            args: <String, Object?>{'error': error},
          ),
        );
      }
    }
  }

  void _onProviderChanged() {
    if (mounted) setState(() {});
    _scheduleScrollToBottom();
  }

  /// Follows the newest message after the next frame, but only while the user
  /// has not scrolled away from the bottom; [force] (the user sent something,
  /// a thread opened) follows regardless. It jumps rather than animates, so a
  /// scroll by the user is never fought by a running animation.
  void _scheduleScrollToBottom({bool force = false}) {
    if (force) _setStick(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_stickToBottom) _jumpToBottom();
      _loadOlderIfNearTop();
    });
  }

  void _jumpToBottom() {
    final ScrollPosition position = _scrollController.position;
    _autoScrolling = true;
    try {
      // Lazily built items make the extent an estimate; a second jump after
      // the layout settles lands on the real end.
      position.jumpTo(position.maxScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients || !_stickToBottom) {
          return;
        }
        final ScrollPosition settled = _scrollController.position;
        if (settled.pixels != settled.maxScrollExtent) {
          _autoScrolling = true;
          try {
            settled.jumpTo(settled.maxScrollExtent);
          } finally {
            _autoScrolling = false;
          }
        }
      });
    } finally {
      _autoScrolling = false;
    }
  }

  void _setStick(bool value) {
    _stickToBottom = value;
    if (_atBottom.value == value) return;
    // Not during layout: a scroll notification can arrive from it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _atBottom.value = _stickToBottom;
    });
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _autoScrolling) return false;
    final ScrollMetrics metrics = notification.metrics;
    // Only the user's own scrolling changes whether the view follows.
    if (notification is ScrollUpdateNotification ||
        notification is ScrollEndNotification ||
        notification is UserScrollNotification) {
      _setStick(metrics.maxScrollExtent - metrics.pixels < 48);
    }
    if (metrics.pixels - metrics.minScrollExtent < 800) {
      _loadOlderIfNearTop();
    }
    return false;
  }

  /// Loads the next older page when the top of what is loaded is in view.
  void _loadOlderIfNearTop() {
    final EngineLlmProvider provider = widget.provider;
    if (!provider.hasOlder || provider.isLoadingOlder) return;
    if (!_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    if (position.pixels - position.minScrollExtent < 800) {
      unawaited(provider.loadOlder());
    }
  }

  void _toggleSearch() => setState(() {
    _searchOpen = !_searchOpen;
    _highlightId = null;
    if (_searchOpen) _showThreadSettings = false;
  });

  /// The search match being shown; its message is tinted.
  String? _highlightId;

  /// Scrolls to a search match, loading it first when it is not on screen.
  /// The search bar stays open over the chat for the next match.
  Future<void> _showSearchHit(ChatMessage hit) async {
    final EngineLlmProvider provider = widget.provider;
    final bool loaded = await provider.loadAround(hit.uuid);
    if (!mounted || !identical(provider, widget.provider)) return;
    if (!loaded) {
      _showErrorToast(
        context,
        context.tr('chat.error.openMessage', "Couldn't open that message."),
      );
      return;
    }
    setState(() {
      _anchorId = hit.uuid;
      _highlightId = hit.uuid;
      _jumpToAnchor = true;
    });
    _setStick(false);
  }

  /// Set while the next conversation build should start at [_anchorId].
  bool _jumpToAnchor = false;

  Widget _conversation(
    List<EngineChatMessage> messages,
    double horizontalPadding,
  ) {
    int split = _anchorId == null
        ? -1
        : messages.indexWhere((EngineChatMessage m) => m.serverId == _anchorId);
    if (split < 0) {
      // First build of this thread, or the anchor is no longer loaded.
      _anchorId = messages.first.serverId;
      split = 0;
    }
    if (_jumpToAnchor) {
      _jumpToAnchor = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _autoScrolling = true;
        try {
          // The anchor starts the second sliver, which is scroll offset 0.
          _scrollController.position.jumpTo(0);
        } finally {
          _autoScrolling = false;
        }
      });
    }

    Widget item(int index) {
      final EngineChatMessage message = messages[index];
      final ToolCallInfo? toolCall = message.toolCall;
      if (toolCall != null) {
        // Tool calls, approvals and sub-agent work are records, not replies:
        // a collapsed card.
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: ToolActivityTile(
            call: toolCall,
            onShowChanges: widget.onShowToolChanges,
          ),
        );
      }
      // One reply can be several text parts with tool cards between them; only
      // its last part carries the timestamp, copy and read-aloud controls,
      // which act on the whole reply.
      final AssistantReplyPart part = assistantReplyPart(messages, index);
      final Widget bubble = _MessageBubble(
        message: message,
        showFooter: part.isLast,
        replyText: part.replyText,
        timestamp: widget.provider.timestampFor(message),
        authorAgentName: message.authorAgentUuid == null
            ? null
            : _agentNameOf(message.authorAgentUuid!),
        hasAuthorAgent: message.authorAgentUuid != null,
        minTouchTarget: widget.minTouchTarget,
        onSpeak:
            _voice.canSpeak &&
                message.origin == EngineChatMessageOrigin.assistant
            ? () => unawaited(_voice.toggleSpeak(message, part.replyText))
            : null,
        isSpeaking: _voice.speakingKey == message,
        streaming: widget.provider.isStreaming(message),
      );
      if (_highlightId == null || message.serverId != _highlightId) {
        return bubble;
      }
      // The search match being shown.
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: AppRadii.standard,
        ),
        child: bubble,
      );
    }

    final double side = horizontalPadding + 14;
    final int anchorIndex = split;
    return Stack(
      children: <Widget>[
        Scrollbar(
          controller: _scrollController,
          child: SelectionArea(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              // Two lists meet at the anchor: older pages are laid out
              // upward from it, so loading them never shifts what is shown.
              child: CustomScrollView(
                controller: _scrollController,
                center: _centerKey,
                // Building further ahead keeps the scroll extent (and so the
                // scrollbar thumb) from changing shape as items come into view.
                cacheExtent: 2500,
                slivers: <Widget>[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(side, 14, side, 0),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (BuildContext context, int i) =>
                            item(anchorIndex - 1 - i),
                        childCount: anchorIndex,
                      ),
                    ),
                  ),
                  SliverPadding(
                    key: _centerKey,
                    padding: EdgeInsets.fromLTRB(
                      side,
                      anchorIndex == 0 ? 14 : 0,
                      side,
                      10,
                    ),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (BuildContext context, int i) => item(anchorIndex + i),
                        childCount: messages.length - anchorIndex,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: side,
          bottom: 12,
          child: ValueListenableBuilder<bool>(
            valueListenable: _atBottom,
            builder: (BuildContext context, bool atBottom, Widget? child) =>
                atBottom ? const SizedBox.shrink() : child!,
            child: Material(
              elevation: 3,
              shape: const CircleBorder(),
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              child: AppIconButton(
                tooltip: context.tr('chat.jumpToLatest', 'Jump to latest'),
                icon: FluentIcons.arrow_down_20_regular,
                minTouchTarget: widget.minTouchTarget,
                onPressed: () => _scheduleScrollToBottom(force: true),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<ChatFileReference> get _activeComposerReferences {
    final TextEditingController controller = _composer;
    return controller is _ComposerTextController
        ? controller.activeReferences
        : const <ChatFileReference>[];
  }

  /// The agent uuids `@mentioned` in the composer right now.
  List<String> get _activeComposerMentions {
    final TextEditingController controller = _composer;
    return controller is _ComposerTextController
        ? controller.activeMentions
        : const <String>[];
  }

  /// The display name of the agent with [uuid]; null when it is not among the
  /// known [EngineChatPanel.agents] (not synced yet).
  String? _agentNameOf(String uuid) {
    for (final AgentInfo agent in widget.agents) {
      if (agent.uuid == uuid) return agent.name;
    }
    return null;
  }

  void _clearComposerContext() {
    final TextEditingController controller = _composer;
    if (controller is _ComposerTextController) {
      controller.clearContext();
    } else {
      controller.clear();
    }
  }

  void _insertComposerFileTag(WorkspaceFileMatch match, _TagQuery query) {
    final TextEditingController controller = _composer;
    if (controller is _ComposerTextController) {
      controller.insertFileTag(match, query);
      return;
    }
    final String token = '#${match.relativePath} ';
    controller.value = TextEditingValue(
      text: controller.text.replaceRange(query.start, query.end, token),
      selection: TextSelection.collapsed(offset: query.start + token.length),
    );
  }

  void _insertComposerAgentMention(AgentInfo agent, _TagQuery query) {
    final TextEditingController controller = _composer;
    if (controller is _ComposerTextController) {
      controller.insertAgentMention(agent, query);
      return;
    }
    final String token = '@${agent.name} ';
    controller.value = TextEditingValue(
      text: controller.text.replaceRange(query.start, query.end, token),
      selection: TextSelection.collapsed(offset: query.start + token.length),
    );
  }

  void _onComposerChanged() {
    _updateMentionSuggestions();
    final _TagQuery? query = _ComposerTextController.currentTagQuery(
      _composer.value,
    );
    _tagSearchDebounce?.cancel();
    if (query == null || widget.workspace == null) {
      if (_tagQuery != null || _fileSuggestions.isNotEmpty) {
        setState(() {
          _tagQuery = null;
          _fileSuggestions = const <WorkspaceFileMatch>[];
        });
      }
      return;
    }
    setState(() => _tagQuery = query);
    _tagSearchDebounce = Timer(
      const Duration(milliseconds: 160),
      () => unawaited(_searchFiles(query)),
    );
  }

  /// Filters the known agents by the open `@mention` query (case-insensitive
  /// name prefix). No network call: agents come from the panel's list.
  void _updateMentionSuggestions() {
    final _TagQuery? query = _ComposerTextController.currentMentionQuery(
      _composer.value,
    );
    if (query == null || widget.agents.isEmpty) {
      if (_mentionQuery != null || _agentSuggestions.isNotEmpty) {
        setState(() {
          _mentionQuery = null;
          _agentSuggestions = const <AgentInfo>[];
        });
      }
      return;
    }
    final String needle = query.query.toLowerCase();
    final List<AgentInfo> matches = <AgentInfo>[
      for (final AgentInfo agent in widget.agents)
        if (agent.name.toLowerCase().startsWith(needle)) agent,
    ];
    setState(() {
      _mentionQuery = query;
      _agentSuggestions = matches;
    });
  }

  void _selectMentionedAgent(AgentInfo agent) {
    final _TagQuery? query = _mentionQuery;
    if (query == null) return;
    _insertComposerAgentMention(agent, query);
    setState(() {
      _mentionQuery = null;
      _agentSuggestions = const <AgentInfo>[];
    });
    _composerFocusNode.requestFocus();
  }

  Future<void> _searchFiles(_TagQuery query) async {
    final Workspace? workspace = widget.workspace;
    if (workspace == null) return;
    final int version = ++_tagSearchVersion;
    try {
      final List<WorkspaceFileMatch> matches = await widget.provider.engine.rest
          .searchFiles(
            workspaceUuid: workspace.uuid,
            query: query.query,
            limit: 12,
          );
      if (!mounted || version != _tagSearchVersion || _tagQuery != query) {
        return;
      }
      setState(() => _fileSuggestions = matches);
    } on Object {
      if (!mounted || version != _tagSearchVersion) return;
      setState(() => _fileSuggestions = const <WorkspaceFileMatch>[]);
    }
  }

  void _selectTaggedFile(WorkspaceFileMatch match) {
    final _TagQuery? query = _tagQuery;
    if (query == null) return;
    _insertComposerFileTag(match, query);
    setState(() {
      _tagQuery = null;
      _fileSuggestions = const <WorkspaceFileMatch>[];
    });
    _composerFocusNode.requestFocus();
  }

  /// The model the next message goes to, if the engine has described it.
  ModelInfo? get _activeModel {
    final String? id =
        _normalizedModelId(widget.provider.modelId) ?? _workspaceDefaultModelId;
    if (id == null) return null;
    for (final ModelInfo model in _models) {
      if (model.id == id) return model;
    }
    return null;
  }

  /// What the engine accepts per kind of file. Asked once; the defaults hold
  /// until it answers or when it cannot be reached.
  Future<void> _loadMediaLimits() async {
    try {
      final MediaLimits limits = await widget.provider.engine.rest
          .mediaLimits();
      if (mounted) setState(() => _limits = limits);
    } on Object catch (error) {
      debugPrint('Could not read the attachment limits: $error');
    }
  }

  /// Stores [bytes] on the engine and returns the attachment that refers to
  /// it. An engine that will not store files (a remote one reached through a
  /// peer link) gets small files inside the message instead.
  Future<ChatAttachment> _storeAttachment({
    required String id,
    required String name,
    required String mediaType,
    required Uint8List bytes,
    required int inlineBytesSoFar,
  }) async {
    try {
      final MessageAttachment stored = await widget.provider.engine.rest
          .uploadMedia(name: name, mediaType: mediaType, bytes: bytes);
      return ChatAttachment.uploaded(
        id: id,
        name: name,
        mediaType: mediaType,
        mediaId: stored.id,
        sizeBytes: stored.size,
        durationMs: stored.durationMs,
      );
    } on Object catch (error) {
      final bool fits =
          bytes.length <= MediaLimits.inlineFileBytes &&
          inlineBytesSoFar + bytes.length <= 4 * MediaLimits.inlineFileBytes;
      if (!fits) {
        throw StateError(
          trs(
            'chat.attach.notStored',
            '{name} could not be stored by the engine ({error}), and it is '
                'too large to send inside the message.',
            args: <String, Object?>{'name': name, 'error': error},
          ),
        );
      }
      debugPrint('Sending $name inside the message: $error');
      return ChatAttachment(
        id: id,
        name: name,
        mediaType: mediaType,
        bytes: bytes,
      );
    }
  }

  Future<void> _pickAttachments() async {
    if (_isAttaching) return;
    try {
      final List<file_selector.XFile> picked = await file_selector.openFiles();
      if (picked.isEmpty) return;
      setState(() => _isAttaching = true);
      final List<ChatAttachment> next = <ChatAttachment>[..._attachments];
      final List<String> refused = <String>[];
      final ModelInfo? model = _activeModel;
      int inlineBytes = next.fold<int>(
        0,
        (int total, ChatAttachment item) =>
            total + (item.isUploaded ? 0 : item.size),
      );
      for (final file_selector.XFile file in picked) {
        final String mediaType = _attachmentMediaType(file.name);
        final String? problem = attachmentProblem(
          fileName: file.name,
          mediaType: mediaType,
          model: model?.capabilities,
          modelName: model?.name,
          canTranscribe: _voice.canDictate,
        );
        if (problem != null) {
          refused.add(problem);
          continue;
        }
        if (next.length >= _limits.maxAttachments) {
          throw StateError(
            trs(
              'chat.attach.tooMany',
              'A message can contain at most {max} attachments.',
              args: <String, Object?>{'max': _limits.maxAttachments},
            ),
          );
        }
        final int length = await file.length();
        final int limit = _limits.limitFor(mediaType);
        if (length > limit) {
          refused.add(
            trs(
              'chat.attach.tooLarge',
              '{name} is {size}, over the {limit} limit for {kind} files.',
              args: <String, Object?>{
                'name': file.name,
                'size': formatByteSize(length),
                'limit': formatByteSize(limit),
                'kind': MediaLimits.kindOf(mediaType),
              },
            ),
          );
          continue;
        }
        final Uint8List bytes = await file.readAsBytes();
        final ChatAttachment stored = await _storeAttachment(
          id: 'attachment-${DateTime.now().microsecondsSinceEpoch}-${next.length}',
          name: file.name,
          mediaType: mediaType,
          bytes: bytes,
          inlineBytesSoFar: inlineBytes,
        );
        if (!stored.isUploaded) inlineBytes += stored.size;
        next.add(stored);
        if (mounted) setState(() => _attachments = List.of(next));
      }
      if (mounted) {
        setState(() => _attachments = next);
        if (refused.isNotEmpty) {
          _showErrorToast(context, refused.join('\n'));
        }
      }
    } on Object catch (error) {
      if (mounted) {
        _showErrorToast(
          context,
          context.tr(
            'chat.error.attachFiles',
            "Couldn't attach the selected files: {error}",
            args: <String, Object?>{'error': error},
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isAttaching = false);
    }
  }

  /// Accepts an image pasted or inserted into the composer (via the text
  /// field's content-insertion hook) and adds it as an attachment, running the
  /// same validation, limits and storage as a file picked with [_pickAttachments].
  Future<void> _acceptInsertedImage(Uint8List bytes, String mediaType) async {
    if (_isAttaching || bytes.isEmpty) return;
    final String extension = _imageExtensionFor(mediaType);
    // Pasted images have no file name, so make a stable, readable one.
    final String name =
        'pasted-image-${DateTime.now().millisecondsSinceEpoch}$extension';
    try {
      setState(() => _isAttaching = true);
      final ModelInfo? model = _activeModel;
      final String? problem = attachmentProblem(
        fileName: name,
        mediaType: mediaType,
        model: model?.capabilities,
        modelName: model?.name,
        canTranscribe: _voice.canDictate,
      );
      if (problem != null) {
        if (mounted) _showErrorToast(context, problem);
        return;
      }
      if (_attachments.length >= _limits.maxAttachments) {
        throw StateError(
          trs(
            'chat.attach.tooMany',
            'A message can contain at most {max} attachments.',
            args: <String, Object?>{'max': _limits.maxAttachments},
          ),
        );
      }
      final int limit = _limits.limitFor(mediaType);
      if (bytes.length > limit) {
        if (mounted) {
          _showErrorToast(
            context,
            context.tr(
              'chat.attach.pastedTooLarge',
              'The pasted image is {size}, over the {limit} limit for {kind} '
                  'files.',
              args: <String, Object?>{
                'size': formatByteSize(bytes.length),
                'limit': formatByteSize(limit),
                'kind': MediaLimits.kindOf(mediaType),
              },
            ),
          );
        }
        return;
      }
      final int inlineBytes = _attachments.fold<int>(
        0,
        (int total, ChatAttachment item) =>
            total + (item.isUploaded ? 0 : item.size),
      );
      final ChatAttachment stored = await _storeAttachment(
        id:
            'attachment-${DateTime.now().microsecondsSinceEpoch}-'
            '${_attachments.length}',
        name: name,
        mediaType: mediaType,
        bytes: bytes,
        inlineBytesSoFar: inlineBytes,
      );
      if (mounted) {
        setState(
          () => _attachments = <ChatAttachment>[..._attachments, stored],
        );
      }
    } on Object catch (error) {
      if (mounted) {
        _showErrorToast(
          context,
          context.tr(
            'chat.error.attachPasted',
            "Couldn't attach the pasted image: {error}",
            args: <String, Object?>{'error': error},
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isAttaching = false);
    }
  }

  /// The file extension for a pasted image's media type, defaulting to `.png`
  /// (what most platforms put on the clipboard).
  static String _imageExtensionFor(String mediaType) =>
      switch (mediaType.toLowerCase()) {
        'image/jpeg' || 'image/jpg' => '.jpg',
        'image/gif' => '.gif',
        'image/webp' => '.webp',
        'image/bmp' => '.bmp',
        _ => '.png',
      };

  /// Removes uploads that were never sent, so the engine does not keep them.
  void _discardUploads(Iterable<ChatAttachment> items) {
    for (final ChatAttachment item in items) {
      final String? mediaId = item.mediaId;
      if (mediaId == null) continue;
      unawaited(
        widget.provider.engine.rest.deleteMedia(mediaId).catchError((
          Object error,
        ) {
          debugPrint('Could not remove the unsent file ${item.name}: $error');
        }),
      );
    }
  }

  void _removeAttachment(String id) {
    _discardUploads(_attachments.where((ChatAttachment item) => item.id == id));
    setState(() {
      _attachments = _attachments
          .where((ChatAttachment item) => item.id != id)
          .toList(growable: false);
    });
  }

  Future<void> _send() async {
    final String typedContent = _composer.text.trim();
    final String content = typedContent.isNotEmpty
        ? typedContent
        : _attachments.isNotEmpty
        ? 'Review the attached file${_attachments.length == 1 ? '' : 's'}.'
        : '';
    if (!widget.isComposerEnabled || content.isEmpty) return;
    if (_isSending) {
      // The agent is still working: guide the running turn instead of waiting.
      if (typedContent.isEmpty) return;
      final bool accepted = widget.provider.sendSteeringMessage(
        content,
        onError: (Object error) {
          if (mounted) {
            _showErrorToast(
              context,
              context.tr(
                'chat.error.send',
                "Couldn't send the message: {error}",
                args: <String, Object?>{'error': error},
              ),
            );
          }
        },
      );
      if (accepted) {
        _clearComposerContext();
        if (mounted) {
          setState(() {
            _fileSuggestions = const <WorkspaceFileMatch>[];
            _tagQuery = null;
            _agentSuggestions = const <AgentInfo>[];
            _mentionQuery = null;
          });
        }
        _scheduleScrollToBottom(force: true);
      }
      return;
    }
    final List<String> mentionedAgents = _activeComposerMentions;
    final ChatFileContext fileContext = ChatFileContext(
      activeFile: widget.activeFile,
      taggedFiles: _activeComposerReferences,
      attachments: List<ChatAttachment>.unmodifiable(_attachments),
    );
    setState(() => _isStarting = true);
    try {
      EngineLlmProvider provider = widget.provider;
      if (widget.thread == null) {
        final MaterializeThreadDraftCallback? materialize =
            widget.onMaterializeThreadDraft;
        if (materialize == null) {
          throw StateError(
            trs(
              'chat.error.draftThread',
              'The draft thread cannot be created.',
            ),
          );
        }
        final String? chosenEngine = widget.provider.executorNodeId;
        provider = await materialize(content);
        // The draft's engine choice follows the new thread and is stored for it.
        if (chosenEngine != null && !identical(provider, widget.provider)) {
          provider.selectExecutor(chosenEngine);
          final String? created = provider.threadUuid;
          if (created != null) {
            unawaited(widget.executors?.saveSelection(created, chosenEngine));
          }
        }
        if (widget.executors case final ExecutorDirectory directory) {
          provider.nodeNameOf = directory.nameOf;
        }
      }
      _clearComposerContext();
      if (mounted) {
        setState(() {
          _attachments = const <ChatAttachment>[];
          _fileSuggestions = const <WorkspaceFileMatch>[];
          _tagQuery = null;
          _agentSuggestions = const <AgentInfo>[];
          _mentionQuery = null;
        });
      }
      final Future<void> turn = provider.runTurn(
        content,
        fileContext: fileContext,
        mentionedAgents: mentionedAgents.isEmpty ? null : mentionedAgents,
      );
      if (mounted) setState(() => _isStarting = false);
      final Future<void> Function()? refreshActiveFile =
          widget.onRefreshActiveFile;
      // Do not hold the composer: the turn keeps running even if this panel
      // is replaced by another thread.
      unawaited(
        turn.then<void>(
          (_) async {
            if (fileContext.activeFile != null && refreshActiveFile != null) {
              try {
                await refreshActiveFile();
              } on Object {
                // A successful turn should not fail because a preview refresh did.
              }
            }
          },
          onError: (Object error) {
            if (mounted) {
              _showErrorToast(
                context,
                context.tr(
                  'chat.error.send',
                  "Couldn't send the message: {error}",
                  args: <String, Object?>{'error': error},
                ),
              );
            }
          },
        ),
      );
    } on Object catch (error) {
      if (mounted) {
        _showErrorToast(
          context,
          context.tr(
            'chat.error.send',
            "Couldn't send the message: {error}",
            args: <String, Object?>{'error': error},
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isStarting = false);
      _scheduleScrollToBottom(force: true);
    }
  }

  bool get _isSending => _isStarting || widget.provider.isBusy;

  void _stopTurn() => unawaited(widget.provider.cancelTurn());

  void _createThread() {
    if (_showThreadSettings) setState(() => _showThreadSettings = false);
    widget.onCreateThread?.call();
  }

  void _toggleThreadSettings() {
    _searchOpen = false;
    // The thread list and the settings share the space of the conversation.
    if (!_showThreadSettings && widget.threadsListVisible) {
      widget.onToggleThreadsList?.call();
    }
    setState(() => _showThreadSettings = !_showThreadSettings);
  }

  void _toggleThreadsList() {
    if (!widget.threadsListVisible && _showThreadSettings) {
      setState(() => _showThreadSettings = false);
    }
    widget.onToggleThreadsList?.call();
  }

  Future<void> _saveThreadSettings(_ThreadSettingsDraft draft) async {
    final ThreadInfo? thread = widget.thread;
    if (thread == null) {
      final UpdateThreadDraftCallback? updateDraft = widget.onUpdateThreadDraft;
      if (updateDraft == null) return;
      updateDraft(title: draft.title, toolsConfig: draft.toolsConfig);
    } else {
      final UpdateThreadCallback? update = widget.onUpdateThread;
      if (update == null) return;
      await update(
        thread: thread,
        title: draft.title,
        toolsConfig: draft.toolsConfig,
        clearToolsConfig: draft.useWorkspaceDefaults,
      );
    }
    if (mounted) setState(() => _showThreadSettings = false);
  }

  @override
  void dispose() {
    _modelLoadVersion++;
    _modelUpdateVersion++;
    _workspaceDefaultLoadVersion++;
    _tagSearchVersion++;
    _tagSearchDebounce?.cancel();
    widget.provider.removeListener(_onProviderChanged);
    DictationShortcut.unregister(this);
    _voice
      ..removeListener(_onVoiceChanged)
      ..dispose();
    _composer
      ..removeListener(_onComposerChanged)
      ..dispose();
    _composerFocusNode.dispose();
    _scrollController.dispose();
    _atBottom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<EngineChatMessage> messages = widget.provider.history.toList(
      growable: false,
    );
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double horizontalPadding = constraints.maxWidth > 770
              ? (constraints.maxWidth - 750) / 2
              : 10;
          Widget gutter(Widget child) => Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: child,
          );
          final bool showThreads =
              widget.threadsListVisible && widget.threadsListBuilder != null;
          final bool showSettings = _showThreadSettings && !showThreads;
          // Either one replaces the conversation and its composer.
          final bool canSearch =
              widget.thread != null && widget.provider.repository != null;
          final bool showSearch =
              _searchOpen && canSearch && !showThreads && !showSettings;
          final bool overlay = showThreads || showSettings;
          // Coming back from an overlay, the view opens at the newest message
          // unless a search hit was just chosen.
          if (_wasOverlay && !overlay && !_jumpToAnchor) {
            _stickToBottom = true;
            _scheduleScrollToBottom(force: true);
          }
          _wasOverlay = overlay;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              gutter(
                _ChatHeader(
                  minTouchTarget: widget.minTouchTarget,
                  title: widget.title?.trim().isNotEmpty ?? false
                      ? widget.title!
                      : context.tr('chat.thread.new', 'New thread'),
                  canCreateThread:

                      widget.isComposerEnabled && widget.onCreateThread != null,
                  canEditThread:
                      (widget.isComposerEnabled || showSettings) &&
                      !_isSending &&
                      widget.workspace != null &&
                      (widget.thread == null
                          ? widget.onUpdateThreadDraft != null
                          : widget.onUpdateThread != null),
                  settingsVisible: showSettings,
                  onCreateThread: _createThread,
                  onEditThread: _toggleThreadSettings,
                  threadsVisible: showThreads,
                  onToggleThreads: widget.threadsListBuilder == null
                      ? null
                      : _toggleThreadsList,
                  searchVisible: showSearch,
                  onToggleSearch: canSearch ? _toggleSearch : null,
                ),
              ),
              Expanded(
                // Unlike gutter(), these two sub-panels are not wrapped in an
                // outer Padding: each applies horizontalPadding + 8 (the chat
                // header's own inset) to its own header/fields, so its list's
                // scrollbar stays flush with the panel's true edge instead of
                // being inset along with everything else.
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: showThreads
                    ? widget.threadsListBuilder!(horizontalPadding + 8)
                    : showSettings &&
                          widget.workspace != null &&
                          widget.provider.repository != null
                    ? _ThreadSettingsPanel(
                        repository: widget.provider.repository!,
                        workspace: widget.workspace!,
                        initialTitle: widget.title,
                        initialToolsConfig:
                            widget.thread?.toolsConfig ??
                            widget.draftToolsConfig,
                        threadUuid: widget.thread?.uuid,
                        isDraft: widget.thread == null,
                        onCancel: _toggleThreadSettings,
                        onSave: _saveThreadSettings,
                        edgePadding: horizontalPadding + 8,
                      )
                    : messages.isEmpty
                    ? _EmptyChat(name: widget.greetingName)
                    : _conversation(messages, horizontalPadding),
                    ),
                    // Floats over the conversation; the composer stays usable.
                    if (showSearch)
                      Positioned(
                        top: 8,
                        left: horizontalPadding + 14,
                        right: horizontalPadding + 14,
                        child: Align(
                          alignment: Alignment.topRight,
                          child: ChatSearchBar(
                          search: (String text) => widget.provider.repository!
                              .searchMessages(widget.thread!.uuid, text),
                          onNavigate: (ChatMessage hit) =>
                              unawaited(_showSearchHit(hit)),
                          onClose: _toggleSearch,
                          onCleared: () => setState(() => _highlightId = null),
                          minTouchTarget: widget.minTouchTarget,
                        ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!overlay)
                if (widget.oauth case final OAuthAuthorization authorization)
                  gutter(
                    _OAuthSignInCard(
                      authorization: authorization,
                      onOpen: widget.onOAuthOpen,
                      onPaste: widget.onOAuthPaste,
                      onCancel: widget.onOAuthCancel,
                      error: widget.oauthError,
                    ),
                  ),
              if (widget.credential case final CredentialRequest request)
                gutter(
                  _CredentialCard(
                    request: request,
                    logo: widget.credentialLogo,
                    isSubmitting: widget.isSubmittingCredential,
                    error: widget.credentialError,
                    onSubmit: widget.onCredentialSubmit,
                    onCancel: widget.onCredentialCancel,
                  ),
                ),
              if (!overlay)
                if (widget.siteAccessOrigin case final String origin)
                  gutter(
                    AppBanner(
                      key: const ValueKey<String>('site-access-banner'),
                      tone: AppBannerTone.warning,
                      title: context.tr(
                        'chat.siteAccess.title',
                        'Allow access to this site?',
                      ),
                      message: context.tr(
                        'chat.siteAccess.message',
                        'The agent needs the browser to let this extension '
                            'use {origin}. The browser only grants that from a '
                            'click.',
                        args: <String, Object?>{'origin': origin},
                      ),
                      actions: <Widget>[
                        TextButton(
                          key: const ValueKey<String>('site-access-decline'),
                          onPressed: widget.onDeclineSiteAccess,
                          child: Text(
                            context.tr('chat.siteAccess.decline', 'Not now'),
                          ),
                        ),
                        FilledButton(
                          key: const ValueKey<String>('site-access-allow'),
                          onPressed: widget.onAllowSiteAccess,
                          child: Text(
                            context.tr('chat.siteAccess.allow', 'Allow'),
                          ),
                        ),
                      ],
                    ),
                  ),
              if (!overlay)
                if (widget.toolApproval case final ToolApprovalRequest request)
                  gutter(
                    _ToolApprovalCard(
                      request: request,
                      onDecision: widget.onToolApproval,
                      onAlways: widget.onToolApprovalAlways,
                    ),
                  ),
              if (!overlay &&
                  (widget.errorMessage != null ||
                      (!widget.isComposerEnabled &&
                          widget.onOpenDevices != null)))
                gutter(
                  _EngineUnreachableNotice(
                    message: widget.errorMessage == null
                        ? context.tr(
                            'chat.engine.unreachable',
                            'No engine is reachable',
                          )
                        : describeChatError(widget.errorMessage!),
                    onOpenDevices: widget.isComposerEnabled
                        ? null
                        : widget.onOpenDevices,
                  ),
                ),
              if (!overlay && widget.executors != null)
                gutter(TaskStatusBar(provider: widget.provider)),
              if (!overlay && _voice.realtime != RealtimeState.off)
                gutter(_VoiceBanner(voice: _voice, onEnd: _toggleRealtime)),
              if (!overlay)
                gutter(
                  _Composer(
                    minTouchTarget: widget.minTouchTarget,
                    controller: _composer,
                    focusNode: _composerFocusNode,
                    models: _models
                        .where((ModelInfo model) => model.isChatModel)
                        .toList(growable: false),
                    selectedModelId: widget.provider.modelId,
                    workspaceDefaultModelId: _workspaceDefaultModelId,
                    activeFile: widget.activeFile,
                    fileSuggestions: _fileSuggestions,
                    agentSuggestions: _agentSuggestions,
                    attachments: _attachments,
                    maxAttachments: _limits.maxAttachments,
                    isAttaching: _isAttaching,
                    isSending: _isSending,
                    isModelUpdating: _isUpdatingModel,
                    enabled: widget.isComposerEnabled,
                    onFileSelected: _selectTaggedFile,
                    onAgentSelected: _selectMentionedAgent,
                    onAddAttachment: () => unawaited(_pickAttachments()),
                    onRemoveAttachment: _removeAttachment,
                    onPasteImage: (Uint8List bytes, String mediaType) =>
                        unawaited(_acceptInsertedImage(bytes, mediaType)),
                    executorPicker: widget.executors == null
                        ? null
                        : ExecutorPicker(
                            provider: widget.provider,
                            directory: widget.executors!,
                            onSelected: _selectExecutor,
                            enabled: widget.isComposerEnabled && !_isSending,
                            minTouchTarget: widget.minTouchTarget,
                          ),
                    onModelSelected: (String modelId) =>
                        unawaited(_selectModel(modelId)),
                    onSend: _send,
                    onStop: _stopTurn,
                    voice: _voice,
                    onToggleVoiceMessage: () =>
                        unawaited(_toggleVoiceMessage()),
                    onStartVoiceMessage: _startVoiceMessage,
                    onSendVoiceMessage: () => unawaited(_sendVoiceMessage()),
                    onCancelVoiceMessage: () =>
                        unawaited(_cancelVoiceMessage()),
                    onToggleRealtime: () => unawaited(_toggleRealtime()),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

final class _EngineUnreachableNotice extends StatelessWidget {
  const _EngineUnreachableNotice({required this.message, this.onOpenDevices});

  final String message;
  final VoidCallback? onOpenDevices;

  @override
  Widget build(BuildContext context) => Padding(
    key: const ValueKey<String>('engine-unreachable-notice'),
    padding: const EdgeInsets.only(bottom: 8),
    child: AppBanner(
      tone: AppBannerTone.warning,
      message: message,
      actions: <Widget>[
        if (onOpenDevices != null)
          TextButton(
            onPressed: onOpenDevices,
            child: Text(context.tr('chat.engine.devices', 'Devices')),
          ),
      ],
    ),
  );
}

final class _ChatHeader extends StatelessWidget {
  const _ChatHeader({
    required this.title,
    required this.canCreateThread,
    required this.canEditThread,
    required this.settingsVisible,
    required this.onCreateThread,
    required this.onEditThread,
    this.threadsVisible = false,
    this.onToggleThreads,
    this.searchVisible = false,
    this.onToggleSearch,
    this.minTouchTarget,
  });

  /// Whether the in-thread search is open, and the button that opens it (null
  /// hides the button: a draft thread has nothing stored to search).
  final bool searchVisible;
  final VoidCallback? onToggleSearch;

  final String title;
  final bool canCreateThread;
  final bool canEditThread;
  final bool settingsVisible;
  final VoidCallback onCreateThread;
  final VoidCallback onEditThread;

  /// Whether the thread list is open, and the button that opens it (null hides
  /// the button).
  final bool threadsVisible;
  final VoidCallback? onToggleThreads;
  final double? minTouchTarget;

  @override
  Widget build(BuildContext context) => AppPanelHeader(
    title: title,
    leading: onToggleSearch == null
        ? null
        : AppIconButton(
            tooltip: searchVisible
                ? context.tr('chat.header.closeSearch', 'Close search')
                : context.tr('chat.search.hint', 'Search this thread'),
            icon: FluentIcons.search_20_regular,
            selected: searchVisible,
            minTouchTarget: minTouchTarget,
            onPressed: onToggleSearch,
          ),
    titleWidget: Tooltip(
      message: settingsVisible
          ? context.tr('chat.header.closeSettings', 'Close thread settings')
          : context.tr('chat.header.settings', 'Thread settings'),
      child: AppListRow(
        title: title,
        titleBold: true,
        dense: true,
        minHeight: minTouchTarget,
        selected: settingsVisible,
        semanticLabel: context.tr(
          'chat.header.settingsSemantic',
          'Thread settings: {title}',
          args: <String, Object?>{'title': title},
        ),
        trailing: const Icon(FluentIcons.settings_16_regular, size: 16),
        onTap: canEditThread ? onEditThread : null,
      ),
    ),
    actions: <Widget>[
      AppIconButton(
        tooltip: context.tr('chat.thread.new', 'New thread'),
        icon: FluentIcons.add_20_regular,
        minTouchTarget: minTouchTarget,
        onPressed: canCreateThread ? onCreateThread : null,
      ),
      if (onToggleThreads != null)
        AppIconButton(
          tooltip: threadsVisible
              ? context.tr('chat.threads.close', 'Close threads')
              : context.tr('chat.threads.title', 'Threads'),
          icon: FluentIcons.chat_multiple_20_regular,
          selected: threadsVisible,
          minTouchTarget: minTouchTarget,
          onPressed: onToggleThreads,
        ),
    ],
  );
}

final class _EmptyChat extends StatelessWidget {
  const _EmptyChat({this.name});

  /// The user's first name, when known.
  final String? name;

  /// A greeting for the time of day.
  static String greeting(BuildContext context, DateTime now, String? name) {
    final String period = now.hour < 5
        ? context.tr('chat.greeting.hello', 'Hello')
        : now.hour < 12
        ? context.tr('chat.greeting.morning', 'Good morning')
        : now.hour < 18
        ? context.tr('chat.greeting.afternoon', 'Good afternoon')
        : context.tr('chat.greeting.evening', 'Good evening');
    final String who = name?.trim() ?? '';
    return who.isEmpty
        ? period
        : context.tr(
            'chat.greeting.withName',
            '{greeting}, {name}',
            args: <String, Object?>{'greeting': period, 'name': who},
          );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              greeting(context, DateTime.now(), name),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                'chat.empty.prompt',
                'What would you like to work on?',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where one assistant text part sits in its reply: a reply is the run of
/// assistant text parts and tool cards between two user (or system) messages.
@visibleForTesting
typedef AssistantReplyPart = ({bool isLast, String replyText});

/// [isLast] is true for a user/system message, and for the last assistant text
/// part of its reply. [replyText] is the whole reply's text (its parts joined by
/// blank lines), or the message's own text when it is not an assistant part.
@visibleForTesting
AssistantReplyPart assistantReplyPart(
  List<EngineChatMessage> messages,
  int index,
) {
  final EngineChatMessage message = messages[index];
  bool isReplyItem(EngineChatMessage m) =>
      m.toolCall != null || m.origin == EngineChatMessageOrigin.assistant;
  if (message.toolCall != null ||
      message.origin != EngineChatMessageOrigin.assistant) {
    return (isLast: true, replyText: message.text);
  }
  int end = index;
  bool isLast = true;
  for (
    int i = index + 1;
    i < messages.length && isReplyItem(messages[i]);
    i++
  ) {
    end = i;
    if (messages[i].toolCall == null && messages[i].text.trim().isNotEmpty) {
      isLast = false;
    }
  }
  if (!isLast) return (isLast: false, replyText: message.text);
  int start = index;
  while (start > 0 && isReplyItem(messages[start - 1])) {
    start--;
  }
  final String replyText = <String>[
    for (int i = start; i <= end; i++)
      if (messages[i].toolCall == null && messages[i].text.trim().isNotEmpty)
        messages[i].text.trim(),
  ].join('\n\n');
  return (isLast: true, replyText: replyText);
}

final class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    this.showFooter = true,
    String? replyText,
    this.timestamp,
    this.authorAgentName,
    this.hasAuthorAgent = false,
    this.onSpeak,
    this.isSpeaking = false,
    this.streaming = false,
    this.minTouchTarget,
  }) : replyText = replyText ?? '';

  /// False for an assistant text part that is not the end of its reply: the
  /// timestamp, badges and buttons are shown once, under the last part.
  final bool showFooter;

  /// What Copy copies: the whole reply for an assistant reply, else this text.
  final String replyText;

  /// Whether this message was authored by an agent (so it shows an author
  /// chip). [authorAgentName] is the resolved name, or null when the agent is
  /// not known to this device, in which case the chip reads "Unknown agent".
  final bool hasAuthorAgent;
  final String? authorAgentName;

  /// True while the reply is still arriving; its open markdown is closed for
  /// display so it is formatted as it streams.
  final bool streaming;

  /// Reads the message aloud; null when no text-to-speech model is set up.
  final VoidCallback? onSpeak;
  final bool isSpeaking;
  final EngineChatMessage message;
  final DateTime? timestamp;
  final double? minTouchTarget;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool isUser = message.origin == EngineChatMessageOrigin.user;
    final bool isSystem = message.origin == EngineChatMessageOrigin.system;
    final bool isAssistant =
        message.origin == EngineChatMessageOrigin.assistant;
    final Color metadataForeground = isUser
        ? colors.onSecondaryContainer.withValues(alpha: 0.7)
        : colors.onSurfaceVariant;
    final String text = message.text;
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (isAssistant && streaming && text.trim().isEmpty)
          const Align(
            alignment: Alignment.centerLeft,
            child: AppTypingIndicator(),
          )
        else if (isAssistant)
          MarkdownPreview(
            text: streaming ? completeStreamingMarkdown(text) : text,
            embedded: true,
            debounce: Duration.zero,
          )
        else
          Text.rich(
            _withReferencePills(
              context,
              text,
              textTheme.bodyMedium?.copyWith(height: 1.45),
            ),
          ),
        if (message.attachments.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              children: <Widget>[
                for (final MessageAttachment item in message.attachments)
                  _AttachmentChip(attachment: item),
              ],
            ),
          ),
        if (showFooter)
          Row(
            children: <Widget>[
              if (timestamp != null)
                Text(
                  _formatTimestamp(timestamp!),
                  style: textTheme.labelSmall?.copyWith(
                    color: metadataForeground,
                  ),
                ),
              if (hasAuthorAgent)
                Padding(
                  padding: EdgeInsets.only(left: timestamp != null ? 8 : 0),
                  child: AppBadge(
                    authorAgentName ??
                        context.tr('chat.message.unknownAgent', 'Unknown agent'),
                    tone: AppBadgeTone.accent,
                    icon: FluentIcons.bot_16_regular,
                    maxWidth: 160,
                  ),
                ),
              if (isAssistant && message.ranOn != null)
                NodeBadge(name: message.ranOn!),
              if (isAssistant && message.elapsed != null)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(
                    _formatElapsed(message.elapsed!),
                    style: textTheme.labelSmall?.copyWith(
                      color: metadataForeground,
                    ),
                  ),
                ),
              if (isAssistant && (message.tokens ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(
                    context.tr(
                      'chat.message.tokens',
                      '{n} tokens',
                      args: <String, Object?>{'n': message.tokens},
                    ),
                    style: textTheme.labelSmall?.copyWith(
                      color: metadataForeground,
                    ),
                  ),
                ),
              const Spacer(),
              if (onSpeak != null)
                AppIconButton(
                  tooltip: isSpeaking
                      ? context.tr('chat.message.stopReading', 'Stop reading')
                      : context.tr('chat.message.readAloud', 'Read aloud'),
                  icon: isSpeaking
                      ? FluentIcons.stop_16_regular
                      : FluentIcons.speaker_2_16_regular,
                  iconSize: 16,
                  minTouchTarget: minTouchTarget,
                  onPressed: onSpeak,
                ),
              AppIconButton(
                tooltip: context.tr('chat.message.copy', 'Copy message'),
                icon: FluentIcons.copy_16_regular,
                iconSize: 16,
                minTouchTarget: minTouchTarget,
                onPressed: (replyText.isEmpty ? text : replyText).isEmpty
                    ? null
                    : () => Clipboard.setData(
                        ClipboardData(
                          text: replyText.isEmpty ? text : replyText,
                        ),
                      ),
              ),
            ],
          ),
      ],
    );
    final AppMessageRole role = isSystem
        ? AppMessageRole.system
        : isUser
        ? AppMessageRole.user
        : AppMessageRole.assistant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppMessageBubble(
        role: role,
        boxed: !isAssistant,
        maxWidthFraction: isUser ? 0.82 : 1,
        child: isSystem
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr('chat.message.notification', 'Notification'),
                    style: textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  content,
                ],
              )
            : content,
      ),
    );
  }
}

final class _ToolApprovalCard extends StatefulWidget {
  const _ToolApprovalCard({
    required this.request,
    required this.onDecision,
    this.onAlways,
  });

  final ToolApprovalRequest request;
  final ValueChanged<bool>? onDecision;
  final VoidCallback? onAlways;

  @override
  State<_ToolApprovalCard> createState() => _ToolApprovalCardState();
}

final class _ToolApprovalCardState extends State<_ToolApprovalCard> {
  /// Longest value shown on one row before it is cut with an ellipsis.
  static const int _valueLimit = 160;

  bool _showAll = false;

  /// The operation as shown to the user ('execute' reads as "Run").
  static String _operationLabel(BuildContext context, String operation) =>
      switch (operation) {
        'execute' => context.tr('chat.approval.opRun', 'Run'),
        'read' => context.tr('chat.approval.opRead', 'Read'),
        'update' => context.tr('chat.approval.opUpdate', 'Update'),
        'delete' => context.tr('chat.approval.opDelete', 'Delete'),
        _ => operation,
      };

  static String _describe(Object? value) {
    final String text = value is String ? value : jsonEncode(value);
    return text.length <= _valueLimit
        ? text
        : '${text.substring(0, _valueLimit)}…';
  }

  @override
  void didUpdateWidget(_ToolApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A different request starts collapsed again.
    if (oldWidget.request.approvalId != widget.request.approvalId) {
      _showAll = false;
    }
  }

  /// One line that says what is being asked, shown while collapsed.
  static String _summary(
    BuildContext context,
    Map<String, dynamic> arguments,
  ) {
    if (arguments.isEmpty) {
      return context.tr('chat.approval.noArgumentsInline', 'no arguments');
    }
    return arguments.entries
        .map(
          (MapEntry<String, dynamic> entry) =>
              '${entry.key}: ${_describe(entry.value)}',
        )
        .join(', ');
  }

  /// Every argument on its own line, plus what approving covers.
  Widget _details(BuildContext context, ColorScheme colors) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final List<MapEntry<String, dynamic>> entries = widget
        .request
        .arguments
        .entries
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (entries.isEmpty)
          Text(
            context.tr('chat.approval.noArguments', 'No arguments.'),

            style: textTheme.bodySmall?.copyWith(fontStyle: FontStyle.italic),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surface.withValues(alpha: 0.55),
                borderRadius: AppRadii.standard,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: SelectionArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (final MapEntry<String, dynamic> entry in entries)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text.rich(
                            TextSpan(
                              children: <InlineSpan>[
                                TextSpan(
                                  text: '${entry.key}: ',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                TextSpan(
                                  text: entry.value is String
                                      ? entry.value as String
                                      : jsonEncode(entry.value),
                                ),
                              ],
                            ),
                            style: textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 6),
        Text(
          widget.request.canRemember && widget.onAlways != null
              ? context.tr(
                  'chat.approval.helpRemember',
                  'Allow once runs this call only; you are asked again next time. '
                      'Always allow stops asking for this tool in this workspace; you '
                      'can take it back in the workspace settings. Deny stops it and '
                      'tells the assistant it was refused.',
                )
              : context.tr(
                  'chat.approval.help',
                  'Allow once runs this call only; you are asked again next time. '
                      'Deny stops it and tells the assistant it was refused.',
                ),
          style: textTheme.labelSmall,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ToolApprovalRequest request = widget.request;
    final ValueChanged<bool>? onDecision = widget.onDecision;
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      child: AppBanner(
        tone: AppBannerTone.warning,
        preface: request.remote
            ? Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  context.tr(
                    'chat.approval.remotePeer',
                    '{peer} wants to use a tool on this device',
                    args: <String, Object?>{
                      'peer':
                          request.peerName ??
                          context.tr(
                            'chat.approval.anotherDevice',
                            'Another device',
                          ),
                    },
                  ),
                  key: const ValueKey<String>('remote-approval-peer'),
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              )
            : null,
        title: context.tr(
          'chat.approval.title',
          'Approval required: {tool}',
          args: <String, Object?>{'tool': request.toolName},
        ),
        message: context.tr(
          'chat.approval.message',
          '{operation}: {summary}',
          args: <String, Object?>{
            'operation': _operationLabel(context, request.operation),
            'summary': _summary(context, request.arguments),
          },
        ),
        messageMaxLines: _showAll ? 1 : 2,
        content: _showAll ? _details(context, colors) : null,
        actions: <Widget>[
          TextButton(
            onPressed: () => setState(() => _showAll = !_showAll),
            child: Text(
              _showAll
                  ? context.tr('chat.approval.hideDetails', 'Hide details')
                  : context.tr('chat.approval.details', 'Details'),
            ),
          ),
          TextButton(
            onPressed: onDecision == null ? null : () => onDecision(false),
            child: Text(context.tr('chat.approval.deny', 'Deny')),
          ),
          if (request.canRemember && widget.onAlways != null)
            OutlinedButton(
              onPressed: onDecision == null ? null : widget.onAlways,
              child: Text(context.tr('chat.approval.alwaysAllow', 'Always allow')),
            ),
          FilledButton(
            onPressed: onDecision == null ? null : () => onDecision(true),
            child: Text(context.tr('chat.approval.allowOnce', 'Allow once')),
          ),
        ],
      ),
    );
  }
}

/// A tool needs the user to sign in. The browser step may land on a page this
/// device cannot reach (the engine redirects to its own loopback address), so
/// pasting the address the browser ended on is a first-class path.
final class _OAuthSignInCard extends StatefulWidget {
  const _OAuthSignInCard({
    required this.authorization,
    required this.onOpen,
    required this.onPaste,
    required this.onCancel,
    this.error,
  }) : super(key: const ValueKey<String>('oauth-signin-card'));

  final OAuthAuthorization authorization;
  final VoidCallback? onOpen;
  final ValueChanged<String>? onPaste;
  final VoidCallback? onCancel;
  final String? error;

  @override
  State<_OAuthSignInCard> createState() => _OAuthSignInCardState();
}

final class _OAuthSignInCardState extends State<_OAuthSignInCard> {
  final TextEditingController _pasted = TextEditingController();

  @override
  void initState() {
    super.initState();
    _pasted.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(_OAuthSignInCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A different sign-in must not inherit text pasted for the previous one.
    if (oldWidget.authorization.authId != widget.authorization.authId) {
      _pasted.clear();
    }
  }

  @override
  void dispose() {
    _pasted.removeListener(_onTextChanged);
    _pasted.dispose();
    super.dispose();
  }

  void _onTextChanged() => setState(() {});

  bool get _canSubmit =>
      widget.onPaste != null && _pasted.text.trim().isNotEmpty;

  void _submit() {
    if (_canSubmit) widget.onPaste!(_pasted.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final String toolName = widget.authorization.toolName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      child: AppBanner(
        tone: AppBannerTone.warning,
        title: toolName.isEmpty
            ? context.tr('chat.signin.title', 'Sign in')
            : context.tr(
                'chat.signin.titleTool',
                'Sign in to {tool}',
                args: <String, Object?>{'tool': toolName},
              ),
        message: context.tr(
          'chat.signin.message',
          'Continue in your browser. If this device is not the one running '
              'the engine, copy the address you end up on and paste it below.',
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                onPressed: widget.onOpen,
                child: Text(
                  context.tr('chat.signin.open', 'Open sign-in page'),
                ),
              ),
            ),
            const SizedBox(height: 8),
            AppFormTheme(
              child: AppTextField(
                controller: _pasted,
                onSubmitted: (_) => _submit(),
                hintText: context.tr(
                  'chat.signin.pasteHint',
                  'Paste the address or code',
                ),
              ),
            ),
            if (widget.error case final String message)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  message,
                  key: const ValueKey<String>('oauth-signin-error'),
                  style: text.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: widget.onCancel,
            child: Text(context.tr('chat.signin.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: _canSubmit ? _submit : null,
            child: Text(context.tr('chat.signin.submit', 'Submit')),
          ),
        ],
      ),
    );
  }
}

/// The assistant needs an API key, token or password for a linked account. The form is private:
/// the value is sent straight to the engine, not through the conversation, so the assistant
/// never sees it.
final class _CredentialCard extends StatelessWidget {
  const _CredentialCard({
    required this.request,
    required this.logo,
    required this.isSubmitting,
    required this.error,
    required this.onSubmit,
    required this.onCancel,
  }) : super(key: const ValueKey<String>('credential-card'));

  final CredentialRequest request;
  final ImageProvider? logo;
  final bool isSubmitting;
  final String? error;
  final void Function(String secret, String? username)? onSubmit;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final String name = request.connectionName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
      child: AppBanner(
        tone: AppBannerTone.warning,
        title: name.isEmpty
            ? context.tr(
                'chat.credential.title',
                'Enter the {secret}',
                args: <String, Object?>{'secret': request.secretLabel},
              )
            : context.tr(
                'chat.credential.titleFor',
                'Enter the {secret} for {name}',
                args: <String, Object?>{
                  'secret': request.secretLabel,
                  'name': name,
                },
              ),
        message: context.tr(
          'chat.credential.message',
          'Type it here, not in the chat. It goes straight to Subconscious and is '
              'stored encrypted. The assistant never sees it.',
        ),
        content: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AppServiceLogo(name: name, image: logo, size: 32),
            const SizedBox(width: 12),
            Expanded(
              child: AppCredentialForm(
                secretLabel: request.secretLabel,
                needsUsername: request.needsUsername,
                isBusy: isSubmitting,
                error: error,
                resetKey: request.requestId,
                submitLabel: context.tr('chat.credential.save', 'Save'),
                onCancel: onCancel,
                onSubmit: (String secret, String? username) =>
                    onSubmit?.call(secret, username),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focusNode,
    required this.models,
    required this.selectedModelId,
    required this.workspaceDefaultModelId,
    required this.activeFile,
    required this.fileSuggestions,
    required this.agentSuggestions,
    required this.attachments,
    this.maxAttachments = 5,
    this.isAttaching = false,
    required this.isSending,
    required this.isModelUpdating,
    required this.enabled,
    required this.onFileSelected,
    required this.onAgentSelected,
    required this.onAddAttachment,
    required this.onRemoveAttachment,
    required this.onPasteImage,
    required this.onModelSelected,
    required this.onSend,
    required this.onStop,
    required this.voice,
    required this.onToggleVoiceMessage,
    required this.onStartVoiceMessage,
    required this.onSendVoiceMessage,
    required this.onCancelVoiceMessage,
    required this.onToggleRealtime,
    this.executorPicker,
    this.minTouchTarget,
    this.readImage = readClipboardImage,
  });

  final double? minTouchTarget;

  /// Reads an image from the clipboard on paste; see [readClipboardImage].
  final ClipboardImageReader readImage;

  /// Optional "run on" control shown next to the send button.
  final Widget? executorPicker;

  final TextEditingController controller;
  final FocusNode focusNode;
  final List<ModelInfo> models;
  final String? selectedModelId;
  final String? workspaceDefaultModelId;
  final ChatFileReference? activeFile;
  final List<WorkspaceFileMatch> fileSuggestions;
  final List<AgentInfo> agentSuggestions;
  final List<ChatAttachment> attachments;
  final bool isSending;
  final bool isModelUpdating;
  final bool enabled;
  final ValueChanged<WorkspaceFileMatch> onFileSelected;
  final ValueChanged<AgentInfo> onAgentSelected;
  final int maxAttachments;
  final bool isAttaching;
  final VoidCallback onAddAttachment;
  final ValueChanged<String> onRemoveAttachment;

  /// Called with an image's bytes and media type when one is pasted or inserted
  /// into the text field, so it can be added as an attachment.
  final void Function(Uint8List bytes, String mediaType) onPasteImage;
  final ValueChanged<String> onModelSelected;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoiceController voice;

  /// Voice messages: tap the microphone to start and again to send, or hold
  /// the send button and release to send. Cancel drops a hold's recording.
  final VoidCallback onToggleVoiceMessage;
  final VoidCallback onStartVoiceMessage;
  final VoidCallback onSendVoiceMessage;
  final VoidCallback onCancelVoiceMessage;
  final VoidCallback onToggleRealtime;

  /// Keyboard handling for the composer field:
  ///   - Enter               → send (when enabled and not mid file-tag pick)
  ///   - Shift+Enter / Ctrl+Enter → insert a newline
  /// Everything else falls through to the text field.
  KeyEventResult _onComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Flutter's paste is text-only, so a screenshot on the clipboard would be
    // dropped. Check for an image first; with none, run the normal text paste.
    if (event is KeyDownEvent &&
        enabled &&
        clipboardImagesSupported &&
        _isPasteShortcut(event.logicalKey)) {
      unawaited(_pasteFromClipboard());
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final bool wantsNewline =
        keyboard.isShiftPressed || keyboard.isControlPressed;
    if (wantsNewline) {
      _insertNewline();
      return KeyEventResult.handled;
    }
    // While a suggestion list (file tags or agent mentions) is open, let Enter
    // reach the field so it does not send a half-typed token out from under
    // the user.
    if (fileSuggestions.isNotEmpty || agentSuggestions.isNotEmpty) {
      return KeyEventResult.ignored;
    }
    if (!enabled) return KeyEventResult.handled;
    onSend();
    return KeyEventResult.handled;
  }

  /// Ctrl+V (Cmd+V on macOS) or Shift+Insert.
  static bool _isPasteShortcut(LogicalKeyboardKey key) {
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed) return false;
    if (key == LogicalKeyboardKey.keyV) {
      return (keyboard.isControlPressed || keyboard.isMetaPressed) &&
          !keyboard.isShiftPressed;
    }
    return key == LogicalKeyboardKey.insert &&
        keyboard.isShiftPressed &&
        !keyboard.isControlPressed;
  }

  /// Attaches a clipboard image, or pastes clipboard text into the field when
  /// there is no image.
  Future<void> _pasteFromClipboard() async {
    ClipboardImageData? image;
    try {
      image = await readImage();
    } on Object catch (error) {
      debugPrint('Could not read an image from the clipboard: $error');
    }
    if (image != null) {
      onPasteImage(image.bytes, image.mediaType);
      return;
    }
    // The field's own paste action lives inside EditableText, below the
    // focus node's context, so invoking from there runs the standard paste.
    final BuildContext? fieldContext = focusNode.context;
    if (fieldContext != null && fieldContext.mounted) {
      Actions.maybeInvoke<PasteTextIntent>(
        fieldContext,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
    }
  }

  void _insertNewline() {
    final TextEditingValue value = controller.value;
    final TextSelection selection = value.selection;
    // No valid caret yet (field never focused): append to the end.
    if (!selection.isValid) {
      final String text = '${value.text}\n';
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      return;
    }
    final String text =
        '${selection.textBefore(value.text)}\n${selection.textAfter(value.text)}';
    final int caret = selection.start + 1;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String? defaultModelId =
        workspaceDefaultModelId?.trim().isNotEmpty ?? false
        ? workspaceDefaultModelId
        : null;
    final String? effectiveModelId = selectedModelId?.trim().isNotEmpty ?? false
        ? selectedModelId
        : defaultModelId;
    final bool hasSelectedModel = models.any(
      (ModelInfo model) => model.id == effectiveModelId,
    );
    final bool hasWorkspaceDefaultModel = models.any(
      (ModelInfo model) => model.id == defaultModelId,
    );
    final bool interactive = enabled && !isSending;
    final bool modelInteractive =
        interactive &&
        !isModelUpdating &&
        (models.isNotEmpty || effectiveModelId != null);
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLowest,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: AppRadii.standard,
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x12000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (agentSuggestions.isNotEmpty)
            AppSuggestionList(
              items: <AppSuggestion>[
                for (final AgentInfo agent in agentSuggestions)
                  AppSuggestion(
                    icon: FluentIcons.bot_20_regular,
                    title: agent.name,
                    subtitle: agent.description,
                  ),
              ],
              onSelected: (int index) =>
                  onAgentSelected(agentSuggestions[index]),
            )
          else if (fileSuggestions.isNotEmpty)
            AppSuggestionList(
              items: <AppSuggestion>[
                for (final WorkspaceFileMatch file in fileSuggestions)
                  _fileSuggestion(file),
              ],
              onSelected: (int index) => onFileSelected(fileSuggestions[index]),
            ),
          if (activeFile != null || attachments.isNotEmpty)
            Padding(
              padding: AppSpacing.standard,
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: <Widget>[
                  if (activeFile case final ChatFileReference file)
                    Tooltip(
                      message: file.label,
                      child: AppBadge(
                        context.tr(
                          'chat.composer.active',
                          'Active: {file}',
                          args: <String, Object?>{'file': file.label},
                        ),
                        icon: FluentIcons.edit_20_regular,
                        maxWidth: 180,
                      ),
                    ),
                  for (final ChatAttachment attachment in attachments)
                    Tooltip(
                      message:
                          '${attachment.name} · ${formatByteSize(attachment.size)}',
                      child: AppBadge(
                        '${attachment.name} · ${formatByteSize(attachment.size)}',
                        icon: _attachmentKindIcon(attachment.kind),
                        maxWidth: 220,
                        deleteTooltip: context.tr(
                          'chat.composer.removeAttachment',
                          'Remove {name}',
                          args: <String, Object?>{'name': attachment.name},
                        ),
                        onDeleted: interactive
                            ? () => onRemoveAttachment(attachment.id)
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          Focus(
            // Enter sends; Shift+Enter and Ctrl+Enter add a newline instead.
            // The Focus sits inside the TextField's own focus scope so it sees
            // the key before EditableText turns a bare Enter into a newline.
            onKeyEvent: _onComposerKey,
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              minLines: 3,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              // Lets an image pasted or inserted into the field arrive as bytes
              // (mobile IME rich paste and platforms that deliver inserted
              // content), which become an attachment like a picked file.
              contentInsertionConfiguration: ContentInsertionConfiguration(
                allowedMimeTypes: const <String>[
                  'image/png',
                  'image/jpeg',
                  'image/gif',
                  'image/webp',
                  'image/bmp',
                ],
                onContentInserted: (KeyboardInsertedContent content) {
                  final Uint8List? data = content.data;
                  if (data != null && data.isNotEmpty) {
                    onPasteImage(data, content.mimeType);
                  }
                },
              ),
              // Enter is handled above; this stops the platform IME from also
              // inserting a line break on mobile soft keyboards.
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText: enabled
                    ? context.tr('chat.composer.hint', 'Ask anything…')
                    : context.tr(
                        'chat.composer.unavailable',
                        'Engine unavailable',
                      ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintStyle: TextStyle(
                  color: colors.onSurfaceVariant.withValues(alpha: 0.33),
                ),
                contentPadding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              ),
            ),
          ),
          Padding(
            padding: AppSpacing.standard,
            child: Row(
              children: <Widget>[
                AppIconButton(
                  tooltip: context.tr('chat.composer.attach', 'Attach files'),
                  icon: FluentIcons.attach_20_regular,
                  iconSize: 19,
                  minTouchTarget: minTouchTarget,
                  onPressed:
                      interactive &&
                          !isAttaching &&
                          attachments.length < maxAttachments
                      ? onAddAttachment
                      : null,
                ),
                if (voice.canRealtime) ...<Widget>[
                  AppSpacing.controlGap,
                  AppIconButton(
                    tooltip: voice.realtime == RealtimeState.off
                        ? context.tr(
                            'chat.composer.talk',
                            'Talk (realtime voice)',
                          )
                        : context.tr(
                            'chat.composer.endVoice',
                            'End voice conversation',
                          ),
                    icon: FluentIcons.headphones_sound_wave_20_regular,
                    iconSize: 19,
                    selected: voice.realtime != RealtimeState.off,
                    minTouchTarget: minTouchTarget,
                    onPressed: enabled ? onToggleRealtime : null,
                  ),
                ],
                AppSpacing.controlGap,
                Expanded(
                  child: AppCompactDropdown<String>(
                    // Uses the kit's default 8 dp on both sides so the Fluent
                    // chevron keeps an even gap from the button's edges.
                    height: minTouchTarget == null || minTouchTarget! < 32
                        ? 32
                        : minTouchTarget!,
                    value: effectiveModelId,
                    hint: Text(
                      models.isEmpty
                          ? context.tr(
                              'chat.composer.noModels',
                              'No models available',
                            )
                          : context.tr(
                              'chat.composer.selectModel',
                              'Select a model',
                            ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    items: <DropdownMenuItem<String>>[
                      if (effectiveModelId != null && !hasSelectedModel)
                        DropdownMenuItem<String>(
                          value: effectiveModelId,
                          child: _modelDropdownLabel(
                            context,
                            effectiveModelId,
                            isDefault: effectiveModelId == defaultModelId,
                          ),
                        ),
                      if (defaultModelId != null &&
                          defaultModelId != effectiveModelId &&
                          !hasWorkspaceDefaultModel)
                        DropdownMenuItem<String>(
                          value: defaultModelId,
                          child: _modelDropdownLabel(
                            context,
                            defaultModelId,
                            isDefault: true,
                          ),
                        ),
                      for (final ModelInfo model in models)
                        DropdownMenuItem<String>(
                          value: model.id,
                          child: _modelDropdownLabel(
                            context,
                            model.name,
                            isDefault: model.id == defaultModelId,
                            modes:
                                model.capabilities?.modes ??
                                const <InputMode>[InputMode.text],
                          ),
                        ),
                    ],
                    onChanged: modelInteractive
                        ? (String? value) {
                            if (value != null) onModelSelected(value);
                          }
                        : null,
                  ),
                ),
                AppSpacing.controlGap,
                // Carries its own trailing gap, so a hidden picker adds none.
                ?executorPicker,
                // Rebuilt as the text changes, so it turns from a microphone
                // into a send arrow as soon as the user types.
                ListenableBuilder(
                  listenable: controller,
                  builder: (BuildContext context, Widget? _) => _SendButton(
                    enabled: enabled,
                    isSending: isSending,
                    canRecord:
                        voice.canDictate && voice.realtime == RealtimeState.off,
                    hasContent:
                        controller.text.trim().isNotEmpty ||
                        attachments.isNotEmpty,
                    dictation: voice.dictation,
                    onSend: onSend,
                    onToggleRecording: onToggleVoiceMessage,
                    onHoldStart: onStartVoiceMessage,
                    onHoldEnd: onSendVoiceMessage,
                    onHoldCancel: onCancelVoiceMessage,
                    minTouchTarget: minTouchTarget,
                  ),
                ),
                if (isSending) ...<Widget>[
                  AppSpacing.controlGap,
                  AppIconButton(
                    tooltip: context.tr('chat.composer.stop', 'Stop'),
                    icon: FluentIcons.stop_20_regular,
                    minTouchTarget: minTouchTarget,
                    onPressed: onStop,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The composer's one action button: send, and record a voice message.
///
/// * With a speech-to-text model and nothing typed it is a microphone: tap to
///   start recording and tap again to send it.
/// * Once there is text (or an attachment) it is the send arrow.
/// * Either way, holding it records, and releasing sends the recording.
///   Dragging off the button before releasing drops the recording instead.
///
/// A voice message is transcribed and sent as the message; it is not put in
/// the composer for editing.
final class _SendButton extends StatelessWidget {
  const _SendButton({
    required this.enabled,
    required this.isSending,
    required this.canRecord,
    required this.hasContent,
    required this.dictation,
    required this.onSend,
    required this.onToggleRecording,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onHoldCancel,
    this.minTouchTarget,
  });

  final bool enabled;
  final bool isSending;

  /// A speech-to-text model is configured and no realtime call is open.
  final bool canRecord;

  /// The composer holds text or attachments to send.
  final bool hasContent;
  final DictationState dictation;
  final VoidCallback onSend;
  final VoidCallback onToggleRecording;
  final VoidCallback onHoldStart;
  final VoidCallback onHoldEnd;
  final VoidCallback onHoldCancel;
  final double? minTouchTarget;

  /// How far outside the button a hold may be released and still send.
  static const double _releaseSlop = 24;

  void _endHold(BuildContext context, LongPressEndDetails details) {
    final Size size =
        (context.findRenderObject() as RenderBox?)?.size ?? Size.zero;
    final Offset at = details.localPosition;
    final bool released =
        at.dx >= -_releaseSlop &&
        at.dy >= -_releaseSlop &&
        at.dx <= size.width + _releaseSlop &&
        at.dy <= size.height + _releaseSlop;
    released ? onHoldEnd() : onHoldCancel();
  }

  @override
  Widget build(BuildContext context) {
    final bool holdable = enabled && canRecord;
    if (dictation == DictationState.transcribing) {
      return AppIconButton(
        tooltip: context.tr('chat.composer.transcribing', 'Transcribing…'),
        icon: FluentIcons.mic_20_regular,
        busy: true,
        minTouchTarget: minTouchTarget,
        onPressed: null,
      );
    }
    if (dictation == DictationState.recording) {
      return AppIconButton(
        tooltip: context.tr('chat.composer.stopAndSend', 'Stop and send'),
        icon: FluentIcons.stop_20_filled,
        iconSize: 18,
        selected: true,
        destructive: true,
        minTouchTarget: minTouchTarget,
        onPressed: onToggleRecording,
        // Ends a hold that started this recording.
        onLongPressEnd: holdable
            ? (LongPressEndDetails details) => _endHold(context, details)
            : null,
      );
    }
    final bool microphone = holdable && !hasContent;
    return AppIconButton(
      tooltip: !enabled
          ? context.tr('chat.composer.unavailable', 'Engine unavailable')
          : microphone
          ? (DictationShortcut.isSupported
                ? context.tr(
                    'chat.composer.recordShortcut',
                    'Record a voice message (tap, or hold and release). '
                        'Shortcut: {shortcut}',
                    args: <String, Object?>{'shortcut': DictationShortcut.label},
                  )
                : context.tr(
                    'chat.composer.record',
                    'Record a voice message (tap, or hold and release)',
                  ))
          : isSending
          ? context.tr('chat.composer.steer', 'Send to the running agent')
          : holdable
          ? context.tr('chat.composer.sendHold', 'Send (hold to record)')
          : context.tr('chat.composer.send', 'Send'),
      icon: microphone
          ? FluentIcons.mic_20_regular
          : FluentIcons.send_20_regular,
      iconSize: microphone ? 19 : null,
      minTouchTarget: minTouchTarget,
      onPressed: !enabled ? null : (microphone ? onToggleRecording : onSend),
      onLongPressStart: holdable ? (_) => onHoldStart() : null,
      onLongPressEnd: holdable
          ? (LongPressEndDetails details) => _endHold(context, details)
          : null,
    );
  }
}

/// Live caption and controls while a realtime voice conversation is open.
final class _VoiceBanner extends StatelessWidget {
  const _VoiceBanner({required this.voice, required this.onEnd});

  final VoiceController voice;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final VoiceLine? last = voice.lines.isEmpty ? null : voice.lines.last;
    final String status = voice.realtime == RealtimeState.connecting
        ? context.tr('chat.voice.connecting', 'Connecting…')
        : voice.toolActivity != null
        ? context.tr('chat.voice.working', 'Working on it…')
        : context.tr('chat.voice.listening', 'Listening');
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: AppBanner(
        title: status,
        message: last == null
            ? ''
            : context.tr(
                'chat.voice.line',
                '{who}: {text}',
                args: <String, Object?>{
                  'who': last.role == 'user'
                      ? context.tr('chat.voice.you', 'You')
                      : context.tr('chat.voice.assistant', 'Assistant'),
                  'text': last.text,
                },
              ),
        messageMaxLines: 2,
        actions: <Widget>[
          TextButton(
            onPressed: onEnd,
            child: Text(context.tr('chat.voice.end', 'End')),
          ),
        ],
      ),
    );
  }
}

final class _TagQuery {
  const _TagQuery(this.query, this.start, this.end);

  final String query;
  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is _TagQuery &&
      other.query == query &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(query, start, end);
}

final class _ComposerTextController extends TextEditingController {
  final Map<String, ChatFileReference> _referencesByToken =
      <String, ChatFileReference>{};

  /// `@name` token → the agent uuid it stands for, mirroring
  /// [_referencesByToken] for `#file` tags.
  final Map<String, String> _mentionsByToken = <String, String>{};

  List<ChatFileReference> get activeReferences {
    final Set<String> seen = <String>{};
    return <ChatFileReference>[
      for (final MapEntry<String, ChatFileReference> entry
          in _referencesByToken.entries)
        if (text.contains(entry.key) &&
            seen.add('${entry.value.rootIndex}:${entry.value.path}'))
          entry.value,
    ];
  }

  /// The agent uuids whose `@name` tokens are still in the text, each once.
  List<String> get activeMentions {
    final Set<String> seen = <String>{};
    return <String>[
      for (final MapEntry<String, String> entry in _mentionsByToken.entries)
        if (text.contains(entry.key) && seen.add(entry.value)) entry.value,
    ];
  }

  void insertFileTag(WorkspaceFileMatch match, _TagQuery query) {
    String token = '#${match.relativePath}';
    final ChatFileReference? collision = _referencesByToken[token];
    if (collision != null &&
        (collision.rootIndex != match.rootIndex ||
            collision.path != match.relativePath)) {
      token = '$token [folder ${match.rootIndex + 1}]';
    }
    _referencesByToken[token] = ChatFileReference(
      rootIndex: match.rootIndex,
      path: match.relativePath,
      label: match.relativePath,
    );
    final String next = text.replaceRange(query.start, query.end, '$token ');
    value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(
        offset: query.start + token.length + 1,
      ),
    );
  }

  void insertAgentMention(AgentInfo agent, _TagQuery query) {
    String token = '@${agent.name}';
    final String? collision = _mentionsByToken[token];
    // Two different agents with the same name: keep them apart with a suffix,
    // like the file-tag path does for colliding paths.
    if (collision != null && collision != agent.uuid) {
      token = '@${agent.name} [${agent.uuid.substring(0, 6)}]';
    }
    _mentionsByToken[token] = agent.uuid;
    final String next = text.replaceRange(query.start, query.end, '$token ');
    value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(
        offset: query.start + token.length + 1,
      ),
    );
  }

  void clearContext() {
    _referencesByToken.clear();
    _mentionsByToken.clear();
    clear();
  }

  static _TagQuery? currentTagQuery(TextEditingValue value) =>
      _currentQuery(value, '#');

  /// The open `@mention` query at the caret, with the same rules as
  /// [currentTagQuery] but keyed on `@`.
  static _TagQuery? currentMentionQuery(TextEditingValue value) =>
      _currentQuery(value, '@');

  static _TagQuery? _currentQuery(TextEditingValue value, String trigger) {
    final TextSelection selection = value.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    final int cursor = selection.extentOffset;
    if (cursor < 0 || cursor > value.text.length) return null;
    final String prefix = value.text.substring(0, cursor);
    final int start = prefix.lastIndexOf(trigger);
    if (start < 0) return null;
    if (start > 0 && !RegExp(r'\s').hasMatch(prefix[start - 1])) return null;
    final String query = prefix.substring(start + 1);
    // A space or a second trigger char ends the query.
    if (RegExp('[\\s$trigger]').hasMatch(query)) return null;
    return _TagQuery(query, start, cursor);
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    // A `#file` tag is false, an `@agent` mention is true: they highlight in
    // different colours so the two kinds of token are told apart.
    final Map<String, bool> tokens = <String, bool>{
      for (final String token in _referencesByToken.keys)
        if (text.contains(token)) token: false,
      for (final String token in _mentionsByToken.keys)
        if (text.contains(token)) token: true,
    };
    if (tokens.isEmpty) return TextSpan(style: style, text: text);
    // Longest first, so a token that contains another wins the match.
    final List<String> ordered = tokens.keys.toList(
      growable: false,
    )..sort((String left, String right) => right.length.compareTo(left.length));
    final ColorScheme colors = Theme.of(context).colorScheme;
    final List<InlineSpan> spans = <InlineSpan>[];
    int cursor = 0;
    while (cursor < text.length) {
      String? nearestToken;
      int nearestIndex = text.length;
      for (final String token in ordered) {
        final int index = text.indexOf(token, cursor);
        if (index >= 0 && index < nearestIndex) {
          nearestIndex = index;
          nearestToken = token;
        }
      }
      if (nearestToken == null) {
        spans.add(TextSpan(text: text.substring(cursor)));
        break;
      }
      if (nearestIndex > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, nearestIndex)));
      }
      final bool isMention = tokens[nearestToken]!;
      spans.add(
        TextSpan(
          text: nearestToken,
          style: style?.copyWith(
            color: isMention
                ? colors.onTertiaryContainer
                : colors.onSecondaryContainer,
            backgroundColor: isMention
                ? colors.tertiaryContainer
                : colors.secondaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      cursor = nearestIndex + nearestToken.length;
    }
    return TextSpan(style: style, children: spans);
  }
}

/// An icon for a kind of attachment, matching the composer and model picker.
IconData _attachmentKindIcon(String kind) => switch (kind) {
  'image' => FluentIcons.image_20_regular,
  'audio' => FluentIcons.music_note_2_20_regular,
  'video' => FluentIcons.video_20_regular,
  'text' => FluentIcons.document_text_20_regular,
  _ => FluentIcons.document_20_regular,
};

/// A file shown on a sent message: its name, an icon for its kind, and its
/// size or duration. Audio that was transcribed shows the transcript as a
/// tooltip.
final class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({required this.attachment});

  final MessageAttachment attachment;

  @override
  Widget build(BuildContext context) {
    final Duration? duration = attachment.duration;
    final String detail = duration != null
        ? formatClockDuration(duration)
        : formatByteSize(attachment.size);
    final String? transcript = attachment.transcript;
    final Widget chip = AppBadge(
      '${attachment.name} · $detail',
      icon: _attachmentKindIcon(attachment.kind),
      maxWidth: 220,
    );
    return transcript == null || transcript.isEmpty
        ? chip
        : Tooltip(message: transcript, child: chip);
  }
}

String _attachmentMediaType(String name) {
  final String lower = name.toLowerCase();
  if (lower.endsWith('.md') || lower.endsWith('.markdown')) {
    return 'text/markdown';
  }
  if (lower.endsWith('.txt') ||
      lower.endsWith('.dart') ||
      lower.endsWith('.py') ||
      lower.endsWith('.js') ||
      lower.endsWith('.ts') ||
      lower.endsWith('.java') ||
      lower.endsWith('.cs') ||
      lower.endsWith('.cpp') ||
      lower.endsWith('.yml') ||
      lower.endsWith('.yaml') ||
      lower.endsWith('.toml')) {
    return 'text/plain';
  }
  if (lower.endsWith('.json')) return 'application/json';
  if (lower.endsWith('.html') || lower.endsWith('.htm')) return 'text/html';
  if (lower.endsWith('.csv')) return 'text/csv';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.docx')) {
    return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
  }
  if (lower.endsWith('.xlsx')) {
    return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  }
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.ogg') || lower.endsWith('.oga')) return 'audio/ogg';
  if (lower.endsWith('.flac')) return 'audio/flac';
  if (lower.endsWith('.aac')) return 'audio/aac';
  if (lower.endsWith('.aif') || lower.endsWith('.aiff')) return 'audio/aiff';
  // Recognised so they are refused with a clear message, not sent as an
  // unreadable "document".
  if (lower.endsWith('.mp4') || lower.endsWith('.m4v')) return 'video/mp4';
  if (lower.endsWith('.mov')) return 'video/quicktime';
  if (lower.endsWith('.webm')) return 'video/webm';
  if (lower.endsWith('.mkv')) return 'video/x-matroska';
  if (lower.endsWith('.avi')) return 'video/x-msvideo';
  return 'application/octet-stream';
}

String? _normalizedModelId(String? value) {
  final String? trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// A model in the composer's picker: its name, and small icons for the inputs
/// it reads beyond text, so the user can see what it accepts. A text-only
/// model shows no icons.
Widget _modelDropdownLabel(
  BuildContext context,
  String name, {
  required bool isDefault,
  List<InputMode> modes = const <InputMode>[InputMode.text],
}) {
  final Widget label = Text.rich(
    TextSpan(
      text: name,
      children: <InlineSpan>[
        if (isDefault)
          TextSpan(
            text: context.tr('chat.model.defaultSuffix', ' (default)'),

            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    ),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
  final List<InputMode> extra = <InputMode>[
    for (final InputMode mode in modes)
      if (mode != InputMode.text) mode,
  ];
  if (extra.isEmpty) return label;
  final Color color = Theme.of(context).colorScheme.onSurfaceVariant;
  return Row(
    children: <Widget>[
      Flexible(child: label),
      const SizedBox(width: 6),
      Tooltip(
        message: context.tr(
          'chat.model.reads',
          'Reads {inputs}',
          args: <String, Object?>{'inputs': inputModeSentence(modes)},
        ),

        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final InputMode mode in extra)
              Padding(
                padding: const EdgeInsets.only(left: 2),
                child: Icon(inputModeIcon(mode), size: 14, color: color),
              ),
          ],
        ),
      ),
    ],
  );
}

String _formatElapsed(Duration d) {
  if (d.inMilliseconds < 1000) return '${d.inMilliseconds} ms';
  if (d.inSeconds < 60)
    return '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';
  return '${d.inMinutes}m ${(d.inSeconds % 60).toString().padLeft(2, '0')}s';
}

/// Renders #path references as rounded pills like attachment chips.
/// Maps a workspace file match to a composer suggestion row: its file name as
/// the title and its folder, right-to-left so the tail stays visible, as the
/// faint subtitle.
AppSuggestion _fileSuggestion(WorkspaceFileMatch file) {
  final String path = file.relativePath.replaceAll('\\', '/');
  final int slash = path.lastIndexOf('/');
  return AppSuggestion(
    icon: FluentIcons.document_20_regular,
    title: path.substring(slash + 1),
    subtitle: slash > 0 ? path.substring(0, slash) : null,
    subtitleRtl: true,
  );
}

TextSpan _withReferencePills(
  BuildContext context,
  String text,
  TextStyle? style,
) {
  final RegExp pattern = RegExp(r'(?<=^|\s)#[^\s#]+');
  final List<InlineSpan> spans = <InlineSpan>[];
  int cursor = 0;
  for (final RegExpMatch m in pattern.allMatches(text)) {
    if (m.start > cursor)
      spans.add(TextSpan(text: text.substring(cursor, m.start)));
    final String label = m.group(0)!.substring(1);
    spans.add(
      WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: AppBadge(label, icon: FluentIcons.document_20_regular),
        ),
      ),
    );
    cursor = m.end;
  }
  if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
  return TextSpan(style: style, children: spans);
}

String _formatTimestamp(DateTime value) {
  final DateTime local = value.toLocal();
  final int hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final String minute = local.minute.toString().padLeft(2, '0');
  final String day = local.day.toString().padLeft(2, '0');
  final String month = local.month.toString().padLeft(2, '0');
  final String period = local.hour < 12 ? 'am' : 'pm';
  return '$day/$month/${local.year} $hour:$minute $period';
}

EdgeInsets _panelToastMargin(BuildContext context) {
  const double inset = 12;
  final Size viewport = MediaQuery.sizeOf(context);
  final RenderObject? renderObject = context.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) {
    return const EdgeInsets.all(inset);
  }
  final Offset origin = renderObject.localToGlobal(Offset.zero);
  final double left = (origin.dx + inset)
      .clamp(inset, viewport.width - inset)
      .toDouble();
  final double right =
      (viewport.width - origin.dx - renderObject.size.width + inset)
          .clamp(inset, viewport.width - inset)
          .toDouble();
  if (left + right >= viewport.width) {
    return const EdgeInsets.all(inset);
  }
  return EdgeInsets.fromLTRB(left, inset, right, inset);
}

void _showErrorToast(BuildContext context, String message) => showAppSnack(
  context,
  message,
  isError: true,
  duration: const Duration(seconds: 5),
  margin: _panelToastMargin(context),
);

final class _ThreadSettingsDraft {
  const _ThreadSettingsDraft({
    required this.title,
    required this.toolsConfig,
    required this.useWorkspaceDefaults,
  });

  final String? title;
  final String? toolsConfig;
  final bool useWorkspaceDefaults;
}

typedef _SaveThreadSettingsCallback = Future<void> Function(
  _ThreadSettingsDraft draft,
);

final class _ThreadSettingsPanel extends StatefulWidget {
  const _ThreadSettingsPanel({
    required this.repository,
    required this.workspace,
    required this.initialTitle,
    required this.initialToolsConfig,
    required this.threadUuid,
    required this.isDraft,
    required this.onCancel,
    required this.onSave,
    this.edgePadding = 12,
  });

  final EngineRepository repository;
  final Workspace workspace;
  final String? initialTitle;
  final String? initialToolsConfig;
  final String? threadUuid;
  final bool isDraft;
  final VoidCallback onCancel;
  final _SaveThreadSettingsCallback onSave;

  /// Left/right inset of the header row and every field, matching the chat
  /// header's own inset so the Cancel/Save buttons line up with it and the
  /// list's scrollbar sits flush with the panel's true edge.
  final double edgePadding;

  @override
  State<_ThreadSettingsPanel> createState() => _ThreadSettingsPanelState();
}

final class _ThreadSettingsPanelState extends State<_ThreadSettingsPanel> {
  late final TextEditingController _titleController;
  ToolCatalog? _catalog;
  Map<String, dynamic> _rawTools = <String, dynamic>{};
  Map<String, bool> _builtinGroups = <String, bool>{};
  Map<String, Map<String, bool>> _builtinTools = <String, Map<String, bool>>{};
  Map<String, bool> _configuredTools = <String, bool>{};
  bool _useWorkspaceDefaults = true;
  bool _builtinEnabled = true;
  bool _configuredEnabled = true;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initialTitle ?? '');
    _useWorkspaceDefaults = widget.initialToolsConfig == null;
    unawaited(_loadCatalog());
  }

  Future<void> _loadCatalog() async {
    try {
      final ToolCatalog catalog = await widget.repository.rest
          .listToolCatalog();
      final Map<String, dynamic> config = _decodeConfig(
        widget.initialToolsConfig ?? widget.workspace.toolsConfig,
      );
      final Map<String, dynamic> builtin = _objectValue(config['builtin']);
      final Map<String, bool> builtinGroups = <String, bool>{};
      final Map<String, Map<String, bool>> builtinTools =
          <String, Map<String, bool>>{};
      for (final MapEntry<String, List<BuiltinToolCatalogEntry>> group
          in catalog.builtin.entries) {
        final Map<String, dynamic> groupConfig = _objectValue(
          builtin[group.key],
        );
        final Map<String, dynamic> tools = _objectValue(groupConfig['tools']);
        builtinGroups[group.key] = _readBool(
          groupConfig,
          'enabled',
          fallback: true,
        );
        builtinTools[group.key] = <String, bool>{
          for (final BuiltinToolCatalogEntry tool in group.value)
            tool.name: _readBool(tools, tool.name, fallback: true),
        };
      }
      final Map<String, dynamic> configured = _objectValue(
        config['configured'],
      );
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _rawTools = config;
        _builtinEnabled = _readBool(config, 'builtin_enabled', fallback: true);
        _configuredEnabled = _readBool(
          config,
          'configured_enabled',
          fallback: true,
        );
        _builtinGroups = builtinGroups;
        _builtinTools = builtinTools;
        _configuredTools = <String, bool>{
          for (final ToolRegistryEntry tool in catalog.configured)
            tool.uuid: _readBool(configured, tool.uuid, fallback: true),
        };
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _showErrorToast(
        context,
        context.tr(
          'chat.error.loadThreadTools',
          "Couldn't load thread tools: {error}",
          args: <String, Object?>{'error': error},
        ),
      );
    }
  }

  String _serializeTools() {
    final Map<String, dynamic> value = _deepCopy(_rawTools)
      ..['builtin_enabled'] = _builtinEnabled
      ..['configured_enabled'] = _configuredEnabled;
    final Map<String, dynamic> builtin = _objectValue(value['builtin']);
    for (final String slug in _builtinGroups.keys) {
      final Map<String, dynamic> group = _objectValue(builtin[slug])
        ..['enabled'] = _builtinGroups[slug];
      final Map<String, dynamic> tools = _objectValue(group['tools']);
      for (final MapEntry<String, bool> tool
          in (_builtinTools[slug] ?? const <String, bool>{}).entries) {
        tools[tool.key] = tool.value;
      }
      group['tools'] = tools;
      builtin[slug] = group;
    }
    value['builtin'] = builtin;
    final Map<String, dynamic> configured = _objectValue(value['configured']);
    for (final MapEntry<String, bool> tool in _configuredTools.entries) {
      configured[tool.key] = tool.value;
    }
    value['configured'] = configured;
    return jsonEncode(value);
  }

  Future<void> _submit() async {
    if (_loading || _saving) return;
    final String title = _titleController.text.trim();
    setState(() => _saving = true);
    try {
      await widget.onSave(
        _ThreadSettingsDraft(
          title: title.isEmpty ? null : title,
          toolsConfig: _useWorkspaceDefaults ? null : _serializeTools(),
          useWorkspaceDefaults: _useWorkspaceDefaults,
        ),
      );
    } on Object catch (error) {
      if (mounted) {
        _showErrorToast(
        context,
        context.tr(
          'chat.error.saveThreadSettings',
          "Couldn't save thread settings: {error}",
          args: <String, Object?>{'error': error},
        ),
      );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.fromLTRB(
        widget.edgePadding,
        8,
        widget.edgePadding,
        12,
      ),
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Widget title = Text(
              context.tr('chat.settings.title', 'Edit Thread'),
              style: AppPanelHeader.titleStyle(context),
            );
            // AppIconButtons already carry their own margin; the gap here is
            // the standard icon-row spacing, not AppButtonRow's wider gap for
            // bigger Cancel/Delete/Save-style buttons.
            final Widget actions = Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                AppIconButton(
                  tooltip: context.tr(
                    'chat.settings.save',
                    'Save thread settings',
                  ),
                  icon: FluentIcons.save_20_regular,
                  busy: _saving,
                  onPressed: _loading || _saving ? null : _submit,
                ),
                AppSpacing.iconRowGap,
                AppIconButton(
                  tooltip: context.tr(
                    'chat.settings.cancel',
                    'Cancel thread settings',
                  ),
                  icon: FluentIcons.dismiss_20_regular,
                  onPressed: _saving ? null : widget.onCancel,
                ),
              ],
            );
            if (constraints.maxWidth >= 255) {
              return Row(children: <Widget>[title, const Spacer(), actions]);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Align(alignment: Alignment.centerLeft, child: title),
                const SizedBox(height: 8),
                actions,
              ],
            );
          },
        ),
        AppFormTheme(
          child: AppTextField(
            label: context.tr('chat.settings.name', 'Thread name'),
            controller: _titleController,
            autofocus: widget.isDraft,
            enabled: !_saving,
            hintText: context.tr('chat.thread.new', 'New thread'),
          ),
        ),
        if (widget.threadUuid case final String threadUuid) ...<Widget>[
          AppFieldLabel(context.tr('chat.settings.uuid', 'Thread UUID')),
          AppFieldRow(
            field: AppFormTheme(
              child: AppTextField(
                key: ValueKey<String>(threadUuid),
                initialValue: threadUuid,
                readOnly: true,
                height: 32,
              ),
            ),
            actions: <Widget>[
              AppIconButton(
                outlined: true,
                tooltip: context.tr('chat.settings.copyUuid', 'Copy thread UUID'),
                icon: FluentIcons.copy_20_regular,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: threadUuid));
                  if (context.mounted) {
                    showAppSnack(
                      context,
                      context.tr('chat.settings.uuidCopied', 'Thread UUID copied'),
                    );
                  }
                },
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        _switchRow(
          context,
          title: context.tr(
            'chat.settings.useDefaults',
            'Use workspace defaults',
          ),
          subtitle: context.tr(
            'chat.settings.inherit',
            'Inherit the tool policy configured for {workspace}.',
            args: <String, Object?>{'workspace': widget.workspace.name},
          ),

          value: _useWorkspaceDefaults,
          onChanged: _loading || _saving
              ? null
              : (bool value) => setState(() => _useWorkspaceDefaults = value),
        ),
        const SizedBox(height: 10),
        if (_loading)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ToolPolicyList(
          catalog: _catalog,
          editable: _toolsEditable,
          builtinEnabled: _builtinEnabled,
          configuredEnabled: _configuredEnabled,
          builtinGroups: _builtinGroups,
          builtinTools: _builtinTools,
          configuredTools: _configuredTools,
          onBuiltinEnabled: (bool value) =>
              _change(() => _builtinEnabled = value),
          onConfiguredEnabled: (bool value) =>
              _change(() => _configuredEnabled = value),
          onGroupChanged: (String group, bool value) =>
              _change(() => _builtinGroups[group] = value),
          onBuiltinToolChanged: (String group, String tool, bool value) =>
              _change(() => _builtinTools[group]![tool] = value),
          onConfiguredToolChanged: (String uuid, bool value) =>
              _change(() => _configuredTools[uuid] = value),
        ),
      ],
    );
  }

  Widget _switchRow(
    BuildContext context, {
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(title),
              if (subtitle != null)
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        AppSwitch(value: value, onChanged: onChanged, semanticLabel: title),
      ],
    ),
  );

  bool get _toolsEditable => !_useWorkspaceDefaults && !_loading && !_saving;

  void _change(VoidCallback update) => setState(update);

  static Map<String, dynamic> _decodeConfig(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <String, dynamic>{};
    try {
      return _objectValue(jsonDecode(raw));
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  static Map<String, dynamic> _objectValue(Object? value) => value is Map
      ? value.map((Object? key, Object? item) => MapEntry('$key', item))
      : <String, dynamic>{};

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> value) =>
      _objectValue(jsonDecode(jsonEncode(value)));

  static bool _readBool(
    Map<String, dynamic> value,
    String key, {
    required bool fallback,
  }) => value[key] is bool ? value[key] as bool : fallback;
}
