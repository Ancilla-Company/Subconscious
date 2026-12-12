import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../account/account_controller.dart';
import '../../chat/engine_llm_provider.dart';
import '../../chat/presentation/engine_chat_panel.dart';
import '../../chat/presentation/threads_list.dart';
import '../../connections/engine_logo.dart';
import '../../context/presentation/context_panel.dart';
import '../../settings/controller/settings_controller.dart';
import '../controller/dashboard_controller.dart';
import 'dashboard_main_panel.dart';
import 'window_composition_bar.dart';

final class DesktopWebDashboardView extends StatefulWidget {
  const DesktopWebDashboardView({
    required this.controller,
    required this.accountController,
    super.key,
  });

  final DashboardController controller;
  final AccountController accountController;

  @override
  State<DesktopWebDashboardView> createState() =>
      _DesktopWebDashboardViewState();
}

final class _DesktopWebDashboardViewState
    extends State<DesktopWebDashboardView> {
  static const double _minimumChatPanelWidth = 140;
  static const double _maximumChatPanelWidth = 600;
  static const double _minimumContextPanelWidth = 180;
  static const double _maximumContextPanelWidth = 600;
  static const double _minimumMainPanelWidth = 300;
  static const double _sidebarAndDividerWidth = 41;
  static const double _resizeDividerWidth = AppPanelDivider.width;

  void _selectPanel(DashboardSection section) {
    widget.controller.updateLayoutState(contextPanelVisible: true);
    unawaited(widget.controller.activateSection(section));
  }

  void _selectPlugin(String uuid) {
    // Don't force the context panel on: a main-only plugin keeps it hidden
    // (effectiveContextPanelVisible), while one with a context view shows it
    // per the user's preference.
    widget.controller.selectPlugin(uuid);
  }

  void _selectAccount() {
    widget.controller.updateLayoutState(contextPanelVisible: true);
    widget.controller.openAccountShortcut();
  }

  @override
  void initState() {
    super.initState();
    widget.controller
      ..addListener(_onControllerChanged)
      ..settings.addListener(_onSettingsChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopWebDashboardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller
      ..removeListener(_onControllerChanged)
      ..settings.removeListener(_onSettingsChanged);
    widget.controller
      ..addListener(_onControllerChanged)
      ..settings.addListener(_onSettingsChanged);
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller
      ..removeListener(_onControllerChanged)
      ..settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final double availableWidth = MediaQuery.sizeOf(context).width;
    final bool isChatPanelVisible = widget.controller.chatPanelVisible;
    final bool isMainPanelVisible = widget.controller.mainPanelVisible;
    final bool isContextPanelVisible =
        widget.controller.effectiveContextPanelVisible;
    final List<DashboardPanel> configuredPanelOrder =
        widget.controller.settings.panelOrder;
    final Set<DashboardPanel> includedPanels = <DashboardPanel>{};
    final List<DashboardPanel> normalizedPanelOrder = <DashboardPanel>[
      for (final DashboardPanel panel in configuredPanelOrder)
        if (includedPanels.add(panel)) panel,
      for (final DashboardPanel panel in DashboardPanel.values)
        if (includedPanels.add(panel)) panel,
    ];
    final List<DashboardPanel> panelOrder = normalizedPanelOrder
        .where(
          (DashboardPanel panel) => switch (panel) {
            DashboardPanel.chat => isChatPanelVisible,
            DashboardPanel.main => isMainPanelVisible,
            DashboardPanel.context => isContextPanelVisible,
          },
        )
        .toList(growable: false);
    final String panelArrangementKey = panelOrder
        .map((DashboardPanel panel) => panel.name)
        .join(':');
    final double dividerLayoutWidth =
        _resizeDividerWidth * (panelOrder.isEmpty ? 0 : panelOrder.length - 1);
    final double maximumContextPanelWidth =
        (availableWidth -
                _sidebarAndDividerWidth -
                dividerLayoutWidth -
                (isChatPanelVisible ? _minimumChatPanelWidth : 0) -
                (isMainPanelVisible ? _minimumMainPanelWidth : 0))
            .clamp(_minimumContextPanelWidth, _maximumContextPanelWidth)
            .toDouble();
    final double contextPanelWidth = widget.controller.contextPanelWidth
        .clamp(_minimumContextPanelWidth, maximumContextPanelWidth)
        .toDouble();
    final double maximumChatPanelWidth =
        (availableWidth -
                _sidebarAndDividerWidth -
                dividerLayoutWidth -
                (isContextPanelVisible ? contextPanelWidth : 0) -
                (isMainPanelVisible ? _minimumMainPanelWidth : 0))
            .clamp(_minimumChatPanelWidth, _maximumChatPanelWidth)
            .toDouble();
    final double chatPanelWidth = widget.controller.chatPanelWidth
        .clamp(_minimumChatPanelWidth, maximumChatPanelWidth)
        .toDouble();
    final List<PluginEntry> railPlugins = <PluginEntry>[
      for (final PluginEntry plugin in widget.controller.settings.plugins)
        if (plugin.enabled && plugin.valid) plugin,
    ];
    final Widget sidebar = _Sidebar(
      selectedPanel: widget.controller.contextSection,
      accountShortcutSelected: widget.controller.accountShortcutSelected,
      accountController: widget.accountController,
      plugins: railPlugins,
      selectedPluginUuid: widget.controller.selectedPluginUuid,
      engineBaseUri: widget.controller.engineBaseUri,
      engineToken: widget.controller.engineToken,
      onPanelSelected: _selectPanel,
      onPluginSelected: _selectPlugin,
      onAccountSelected: _selectAccount,
    );
    const Widget sidebarDivider = AppVerticalRule();
    final int mainPanelIndex = panelOrder.indexOf(DashboardPanel.main);
    final int chatPanelIndex = panelOrder.indexOf(DashboardPanel.chat);
    final int flexiblePanelIndex = mainPanelIndex >= 0
        ? mainPanelIndex
        : chatPanelIndex >= 0
        ? chatPanelIndex
        : panelOrder.isEmpty
        ? -1
        : 0;
    final List<Widget> configuredPanels = <Widget>[
      for (int index = 0; index < panelOrder.length; index++) ...<Widget>[
        if (index > 0)
          AppPanelDivider(
            onDragStart: (DragStartDetails details) => _beginResize(
              leftIndex: index - 1,
              rightIndex: index,
              flexiblePanelIndex: flexiblePanelIndex,
              panelOrder: panelOrder,
              pointerX: details.globalPosition.dx,
              chatPanelWidth: chatPanelWidth,
              contextPanelWidth: contextPanelWidth,
            ),
            onDragUpdate: (DragUpdateDetails details) => _updateResize(
              pointerX: details.globalPosition.dx,
              maximumChatPanelWidth: maximumChatPanelWidth,
              maximumContextPanelWidth: maximumContextPanelWidth,
            ),
            onDragEnd: (_) => _resize = null,
            onKeyboardResize: (double delta) => _resizeByKeyboard(
              delta: delta,
              leftIndex: index - 1,
              rightIndex: index,
              flexiblePanelIndex: flexiblePanelIndex,
              panelOrder: panelOrder,
              chatPanelWidth: chatPanelWidth,
              contextPanelWidth: contextPanelWidth,
              maximumChatPanelWidth: maximumChatPanelWidth,
              maximumContextPanelWidth: maximumContextPanelWidth,
            ),
            semanticValue: _dividerWidthText(
              leftIndex: index - 1,
              rightIndex: index,
              flexiblePanelIndex: flexiblePanelIndex,
              panelOrder: panelOrder,
              chatPanelWidth: chatPanelWidth,
              contextPanelWidth: contextPanelWidth,
            ),
            semanticIncreasedValue: _dividerWidthText(
              leftIndex: index - 1,
              rightIndex: index,
              flexiblePanelIndex: flexiblePanelIndex,
              panelOrder: panelOrder,
              chatPanelWidth: chatPanelWidth,
              contextPanelWidth: contextPanelWidth,
              moveBy: AppPanelDivider.keyboardStep,
            ),
            semanticDecreasedValue: _dividerWidthText(
              leftIndex: index - 1,
              rightIndex: index,
              flexiblePanelIndex: flexiblePanelIndex,
              panelOrder: panelOrder,
              chatPanelWidth: chatPanelWidth,
              contextPanelWidth: contextPanelWidth,
              moveBy: -AppPanelDivider.keyboardStep,
            ),
          ),
        _buildPanel(
          panelOrder[index],
          chatPanelWidth: chatPanelWidth,
          contextPanelWidth: contextPanelWidth,
          expandsToFill: index == flexiblePanelIndex,
        ),
      ],
    ];
    // Chat-only has no sidebar: the window is just the chat.
    final bool chatOnly = widget.controller.chatOnly;
    final bool sidebarOnRight =
        widget.controller.settings.sidebarPosition ==
        DashboardSidebarPosition.right;

    return Scaffold(
      body: Column(
        children: <Widget>[
          EngineCompositionBar(controller: widget.controller),
          Expanded(
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                // Rule under the title/caption bar. This wide shell is only
                // used by the desktop app and the full-width web app; the
                // narrow mobile/extension clients use MobileDashboardView
                // (its own app bar), so the rule belongs here unconditionally.
                border: Border(top: BorderSide(color: colors.outlineVariant)),
              ),
              child: Row(
                children: <Widget>[
                  if (!sidebarOnRight && !chatOnly) ...<Widget>[
                    sidebar,
                    sidebarDivider,
                  ],
                  Expanded(
                    child: panelOrder.isEmpty
                        ? Center(
                            child: SvgPicture.asset(
                              'windows/runner/resources/icon_title.svg',
                              width: 88,
                              height: 88,
                              colorFilter: ColorFilter.mode(
                                colors.onSurface,
                                BlendMode.srcIn,
                              ),
                              semanticsLabel: context.tr(
                                'dashboard.caption.logo',
                                'Subconscious logo',
                              ),
                            ),
                          )
                        : Row(
                            key: ValueKey<String>(panelArrangementKey),
                            mainAxisAlignment: mainPanelIndex < 0
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: configuredPanels,
                          ),
                  ),
                  if (sidebarOnRight && !chatOnly) ...<Widget>[
                    sidebarDivider,
                    sidebar,
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPanel(
    DashboardPanel panel, {
    required double chatPanelWidth,
    required double contextPanelWidth,
    required bool expandsToFill,
  }) {
    final Key key = ValueKey<DashboardPanel>(panel);
    final Widget child = switch (panel) {
      DashboardPanel.chat => ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[
            widget.controller,
            widget.accountController,
          ]),
          builder: (BuildContext context, Widget? child) {
            final EngineLlmProvider? provider = widget.controller.chatProvider;
            // The composer is never hidden: with nothing loaded (or a failed
            // load) the panel shows a disabled composer and the reason in a
            // popup above it.
            final bool loading =
                widget.controller.isLoading || widget.controller.isLoadingChat;
            {
              return EngineChatPanel(
                key: ValueKey<int>(widget.controller.chatSessionVersion),
                provider: provider ?? widget.controller.fallbackChatProvider,
                greetingName: widget.accountController.greetingName,
                agents: widget.controller.agents,
                // Read from the display, not the platform or window width.
                minTouchTarget: AppDensity.minTouchTarget(context),
                isComposerEnabled:
                    provider != null && widget.controller.isConnected,
                errorMessage: loading && provider == null
                    ? null
                    : widget.controller.chatError ??
                          (provider == null
                              ? widget.controller.error ??
                                    context.tr(
                                      'dashboard.chat.selectWorkspace',
                                      'Select a workspace to start chatting.',
                                    )
                              : null),
                workspace: widget.controller.threadsWorkspace,
                activeFile: widget.controller.activeFileReference == null
                    ? null
                    : ChatFileReference(
                        rootIndex:
                            widget.controller.activeFileReference!.rootIndex,
                        path: widget.controller.activeFileReference!.path,
                      ),
                thread: widget.controller.selectedThread,
                onCreateThread: widget.controller.beginThreadDraft,
                onMaterializeThreadDraft:
                    widget.controller.materializeThreadDraft,
                onUpdateThreadDraft: widget.controller.updateThreadDraft,
                onRefreshActiveFile: widget.controller.refreshOpenFile,
                onShowToolChanges: widget.controller.showToolCallChanges,
                siteAccessOrigin: widget.controller.pendingSiteAccessOrigin,
                onAllowSiteAccess: () =>
                    unawaited(widget.controller.allowSiteAccess()),
                onDeclineSiteAccess: widget.controller.declineSiteAccess,
                toolApproval: widget.controller.pendingToolApproval,
                onToolApproval: (bool approved) => unawaited(
                  widget.controller.respondToToolApproval(approved),
                ),
                onToolApprovalAlways: () => unawaited(
                  widget.controller.respondToToolApproval(true, remember: true),
                ),
                oauth: widget.controller.pendingOAuth,
                onOAuthOpen: () =>
                    unawaited(widget.controller.openOAuthSignIn()),
                onOAuthPaste: (String pasted) =>
                    unawaited(widget.controller.completeOAuthFromPaste(pasted)),
                onOAuthCancel: () => unawaited(widget.controller.cancelOAuth()),
                oauthError: widget.controller.oauthError == null
                    ? null
                    : describeChatError(widget.controller.oauthError!),
                credential: widget.controller.pendingCredential,
                credentialLogo: engineLogoImage(
                  widget.controller.repository?.rest,
                  widget.controller.pendingCredential?.logoUrl,
                ),
                isSubmittingCredential: widget.controller.isSubmittingCredential,
                onCredentialSubmit: (String secret, String? username) =>
                    unawaited(
                      widget.controller.submitCredential(
                        secret,
                        username: username,
                      ),
                    ),
                onCredentialCancel: () =>
                    unawaited(widget.controller.cancelCredential()),
                credentialError: widget.controller.credentialError == null
                    ? null
                    : describeChatError(widget.controller.credentialError!),
                onUpdateThread:
                    ({
                      required ThreadInfo thread,
                      String? title,
                      String? defaultModelId,
                      String? toolsConfig,
                      required bool clearToolsConfig,
                    }) => widget.controller.updateThreadSettings(
                      thread: thread,
                      title: title,
                      defaultModelId: defaultModelId,
                      toolsConfig: toolsConfig,
                      clearToolsConfig: clearToolsConfig,
                    ),
                title:
                    widget.controller.selectedThread?.title ??
                    widget.controller.pendingDraftTitle,
                draftToolsConfig: widget.controller.pendingDraftToolsConfig,
                executors: widget.controller.executors,
                threadsListBuilder: (double edgePadding) => ThreadsList(
                  controller: widget.controller,
                  minTouchTarget: AppDensity.minTouchTarget(context),
                  // The title bar has the picker in the normal window; the
                  // small chat-only window has none, so the panel carries it.
                  showWorkspacePicker: !titleBarShowsWorkspacePicker(
                    widget.controller,
                  ),
                  edgePadding: edgePadding,
                ),
                threadsListVisible: widget.controller.threadsListVisible,
                onToggleThreadsList: () =>
                    widget.controller.setThreadsListVisible(
                      !widget.controller.threadsListVisible,
                    ),
              );
            }
          },
        ),
      ),
      DashboardPanel.main => DashboardMainPanel(
        controller: widget.controller,
        accountController: widget.accountController,
      ),
      DashboardPanel.context => ContextPanel(
        screen: widget.controller.contextSection,
        controller: widget.controller,
        minTouchTarget: AppDensity.minTouchTarget(context),
      ),
    };
    if (expandsToFill) return Expanded(key: key, child: child);
    return SizedBox(
      key: key,
      width: panel == DashboardPanel.chat ? chatPanelWidth : contextPanelWidth,
      child: child,
    );
  }

  DashboardPanel _panelForDivider({
    required int leftIndex,
    required int rightIndex,
    required int flexiblePanelIndex,
    required List<DashboardPanel> panelOrder,
  }) {
    final DashboardPanel left = panelOrder[leftIndex];
    final DashboardPanel right = panelOrder[rightIndex];
    if (leftIndex == flexiblePanelIndex) return right;
    if (rightIndex == flexiblePanelIndex) return left;
    return flexiblePanelIndex < leftIndex ? right : left;
  }

  /// The panel being resized by the current divider drag, with the pointer
  /// position and panel width when the drag began.
  _PanelResize? _resize;

  void _beginResize({
    required int leftIndex,
    required int rightIndex,
    required int flexiblePanelIndex,
    required List<DashboardPanel> panelOrder,
    required double pointerX,
    required double chatPanelWidth,
    required double contextPanelWidth,
  }) {
    final DashboardPanel panel = _panelForDivider(
      leftIndex: leftIndex,
      rightIndex: rightIndex,
      flexiblePanelIndex: flexiblePanelIndex,
      panelOrder: panelOrder,
    );
    if (panel == DashboardPanel.main) {
      _resize = null;
      return;
    }
    _resize = _PanelResize(
      panel: panel,
      isLeftPanel: panel == panelOrder[leftIndex],
      startPointerX: pointerX,
      startWidth: panel == DashboardPanel.chat
          ? chatPanelWidth
          : contextPanelWidth,
    );
  }

  /// Width of the panel a divider resizes, or null when it resizes the
  /// flexible main panel (which cannot be set directly).
  double? _resizedPanelWidth({
    required int leftIndex,
    required int rightIndex,
    required int flexiblePanelIndex,
    required List<DashboardPanel> panelOrder,
    required double chatPanelWidth,
    required double contextPanelWidth,
  }) {
    final DashboardPanel panel = _panelForDivider(
      leftIndex: leftIndex,
      rightIndex: rightIndex,
      flexiblePanelIndex: flexiblePanelIndex,
      panelOrder: panelOrder,
    );
    return switch (panel) {
      DashboardPanel.chat => chatPanelWidth,
      DashboardPanel.context => contextPanelWidth,
      DashboardPanel.main => null,
    };
  }

  /// The resized panel's width as screen-reader text, after the divider moves
  /// [moveBy] pixels right. Null when the divider resizes the flexible panel.
  String? _dividerWidthText({
    required int leftIndex,
    required int rightIndex,
    required int flexiblePanelIndex,
    required List<DashboardPanel> panelOrder,
    required double chatPanelWidth,
    required double contextPanelWidth,
    double moveBy = 0,
  }) {
    final double? width = _resizedPanelWidth(
      leftIndex: leftIndex,
      rightIndex: rightIndex,
      flexiblePanelIndex: flexiblePanelIndex,
      panelOrder: panelOrder,
      chatPanelWidth: chatPanelWidth,
      contextPanelWidth: contextPanelWidth,
    );
    if (width == null) return null;
    final DashboardPanel panel = _panelForDivider(
      leftIndex: leftIndex,
      rightIndex: rightIndex,
      flexiblePanelIndex: flexiblePanelIndex,
      panelOrder: panelOrder,
    );
    final bool isLeftPanel = panel == panelOrder[leftIndex];
    final double moved = width + (isLeftPanel ? moveBy : -moveBy);
    return context.tr(
      'dashboard.divider.pixels',
      '{n} pixels',
      args: <String, Object?>{'n': moved.round()},
    );
  }

  /// Keyboard / assistive-technology resize: [delta] is how far the divider
  /// moves (negative = left). Persists through the same layout state as drag.
  void _resizeByKeyboard({
    required double delta,
    required int leftIndex,
    required int rightIndex,
    required int flexiblePanelIndex,
    required List<DashboardPanel> panelOrder,
    required double chatPanelWidth,
    required double contextPanelWidth,
    required double maximumChatPanelWidth,
    required double maximumContextPanelWidth,
  }) {
    final DashboardPanel panel = _panelForDivider(
      leftIndex: leftIndex,
      rightIndex: rightIndex,
      flexiblePanelIndex: flexiblePanelIndex,
      panelOrder: panelOrder,
    );
    final bool isLeftPanel = panel == panelOrder[leftIndex];
    final double change = isLeftPanel ? delta : -delta;
    switch (panel) {
      case DashboardPanel.chat:
        widget.controller.updateLayoutState(
          chatPanelWidth: (chatPanelWidth + change)
              .clamp(_minimumChatPanelWidth, maximumChatPanelWidth)
              .toDouble(),
        );
      case DashboardPanel.context:
        widget.controller.updateLayoutState(
          contextPanelWidth: (contextPanelWidth + change)
              .clamp(_minimumContextPanelWidth, maximumContextPanelWidth)
              .toDouble(),
        );
      case DashboardPanel.main:
        break;
    }
  }

  /// Sets the width from the pointer's distance since the drag began, not
  /// from per-event deltas. Deltas are lost when several arrive before a
  /// rebuild and drift once a panel hits its limit; the pointer position keeps
  /// the divider under the cursor.
  void _updateResize({
    required double pointerX,
    required double maximumChatPanelWidth,
    required double maximumContextPanelWidth,
  }) {
    final _PanelResize? resize = _resize;
    if (resize == null) return;
    final double moved = pointerX - resize.startPointerX;
    final double width =
        resize.startWidth + (resize.isLeftPanel ? moved : -moved);
    switch (resize.panel) {
      case DashboardPanel.chat:
        widget.controller.updateLayoutState(
          chatPanelWidth: width
              .clamp(_minimumChatPanelWidth, maximumChatPanelWidth)
              .toDouble(),
        );
      case DashboardPanel.context:
        widget.controller.updateLayoutState(
          contextPanelWidth: width
              .clamp(_minimumContextPanelWidth, maximumContextPanelWidth)
              .toDouble(),
        );
      case DashboardPanel.main:
        break;
    }
  }
}

final class _PanelResize {
  const _PanelResize({
    required this.panel,
    required this.isLeftPanel,
    required this.startPointerX,
    required this.startWidth,
  });

  final DashboardPanel panel;
  final bool isLeftPanel;
  final double startPointerX;
  final double startWidth;
}

final class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.selectedPanel,
    required this.accountShortcutSelected,
    required this.accountController,
    required this.plugins,
    required this.selectedPluginUuid,
    required this.engineBaseUri,
    required this.engineToken,
    required this.onPanelSelected,
    required this.onPluginSelected,
    required this.onAccountSelected,
  });

  final DashboardSection selectedPanel;
  final bool accountShortcutSelected;
  final AccountController accountController;

  /// Installed, enabled, valid plugins, each shown as its own rail icon.
  final List<PluginEntry> plugins;
  final String? selectedPluginUuid;
  final Uri? engineBaseUri;
  final String? engineToken;
  final ValueChanged<DashboardSection> onPanelSelected;
  final ValueChanged<String> onPluginSelected;
  final VoidCallback onAccountSelected;

  static const EdgeInsets _buttonPadding = EdgeInsets.fromLTRB(4, 4, 4, 0);

  Widget _button({
    required IconData icon,
    required IconData selectedIcon,
    required String tooltip,
    required bool selected,
    required VoidCallback onPressed,
  }) => Padding(
    padding: _buttonPadding,
    child: AppIconButton(
      icon: icon,
      selectedIcon: selectedIcon,
      tooltip: tooltip,
      selected: selected,
      onPressed: onPressed,
    ),
  );

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).colorScheme.surface,
    child: SizedBox(
      width: 40,
      child: Column(
        children: <Widget>[
          _button(
            icon: FluentIcons.apps_24_regular,
            selectedIcon: FluentIcons.apps_24_filled,
            tooltip: context.tr('nav.workspaces', 'Workspaces'),
            selected: selectedPanel == DashboardSection.workspaces,
            onPressed: () => onPanelSelected(DashboardSection.workspaces),
          ),
          _button(
            icon: FluentIcons.bot_24_regular,
            selectedIcon: FluentIcons.bot_24_filled,
            tooltip: context.tr('nav.agents', 'Agents'),
            selected: selectedPanel == DashboardSection.agents,
            onPressed: () => onPanelSelected(DashboardSection.agents),
          ),
          _button(
            icon: FluentIcons.document_copy_24_regular,
            selectedIcon: FluentIcons.document_copy_24_filled,
            tooltip: context.tr('nav.files', 'Files'),
            selected: selectedPanel == DashboardSection.files,
            onPressed: () => onPanelSelected(DashboardSection.files),
          ),
          // Installed plugins live in their own group between Files and the
          // settings divider: a divider, then one icon per plugin. The top
          // padding (the same 4 the rail buttons use) keeps the divider off the
          // bottom of the Files button.
          if (plugins.isNotEmpty) ...<Widget>[
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: AppSidebarDivider(),
            ),
            for (final PluginEntry plugin in plugins)
              Padding(
                padding: _buttonPadding,
                child: _PluginRailButton(
                  plugin: plugin,
                  engineBaseUri: engineBaseUri,
                  engineToken: engineToken,
                  selected:
                      selectedPanel == DashboardSection.plugins &&
                      selectedPluginUuid == plugin.uuid,
                  onPressed: () => onPluginSelected(plugin.uuid),
                ),
              ),
          ],
          const Spacer(),
          const AppSidebarDivider(),
          _button(
            icon: FluentIcons.settings_24_regular,
            selectedIcon: FluentIcons.settings_24_filled,
            tooltip: context.tr('nav.settings', 'Settings'),
            selected:
                selectedPanel == DashboardSection.settings &&
                !accountShortcutSelected,
            onPressed: () => onPanelSelected(DashboardSection.settings),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: AnimatedBuilder(
              animation: accountController,
              builder: (BuildContext context, Widget? child) => _button(
                icon: FluentIcons.person_24_regular,
                selectedIcon: FluentIcons.person_24_filled,
                tooltip: accountController.sidebarTooltip,
                selected:
                    selectedPanel == DashboardSection.settings &&
                    accountShortcutSelected,
                onPressed: onAccountSelected,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// A single installed plugin's rail icon. Shows the plugin's manifest SVG
/// (served by the engine, tinted for light/dark) when it has one, falling back
/// to a puzzle-piece [AppIconButton]. Acts like a selectable rail button.
final class _PluginRailButton extends StatelessWidget {
  const _PluginRailButton({
    required this.plugin,
    required this.engineBaseUri,
    required this.engineToken,
    required this.selected,
    required this.onPressed,
  });

  final PluginEntry plugin;
  final Uri? engineBaseUri;
  final String? engineToken;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final String tooltip = plugin.name.trim().isNotEmpty
        ? plugin.name
        : plugin.pluginId;
    final String? icon = plugin.icon;
    final bool hasSvgIcon =
        engineBaseUri != null &&
        icon != null &&
        icon.toLowerCase().endsWith('.svg');
    if (!hasSvgIcon) {
      return AppIconButton(
        icon: FluentIcons.puzzle_piece_24_regular,
        selectedIcon: FluentIcons.puzzle_piece_24_filled,
        tooltip: tooltip,
        selected: selected,
        onPressed: onPressed,
      );
    }
    final String token = engineToken ?? '';
    final String baseText = engineBaseUri.toString();
    final String base = baseText.endsWith('/') ? baseText : '$baseText/';
    final String encodedIcon = icon
        .split('/')
        .where((String segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    final String iconUrl = Uri.parse(base)
        .resolve('plugins/${Uri.encodeComponent(plugin.uuid)}/file/$encodedIcon')
        .toString();
    return AppIconButton(
      // The fallback glyph used while busy or if the SVG fails to load.
      icon: FluentIcons.puzzle_piece_24_regular,
      selectedIcon: FluentIcons.puzzle_piece_24_filled,
      tooltip: tooltip,
      selected: selected,
      onPressed: onPressed,
      iconBuilder: (Color color, double size) => SvgPicture.network(
        iconUrl,
        headers: <String, String>{
          if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        },
        width: size,
        height: size,
        colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
        placeholderBuilder: (_) =>
            Icon(FluentIcons.puzzle_piece_24_regular, size: size, color: color),
      ),
    );
  }
}
