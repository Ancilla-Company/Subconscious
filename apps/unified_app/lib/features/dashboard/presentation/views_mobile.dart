import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../account/account_controller.dart';
import '../../chat/engine_llm_provider.dart';
import '../../account/presentation/account_panel.dart';
import '../../chat/presentation/engine_chat_panel.dart';
import '../../chat/presentation/threads_list.dart';
import '../../connections/engine_logo.dart';
import '../../context/presentation/context_panel.dart';
import '../../hive/hive_runtime.dart';
import '../controller/dashboard_controller.dart';
import 'dashboard_main_panel.dart';

final class MobileDashboardView extends StatelessWidget {
  const MobileDashboardView({
    required this.controller,
    required this.accountController,
    super.key,
  });

  final DashboardController controller;
  final AccountController accountController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge(<Listenable>[controller, accountController]),
    builder: (BuildContext context, Widget? child) => Theme(
      // The app bar, drawer and every panel share the form template, as on the
      // wide layout.
      data: appFormTheme(context),
      child: Builder(
        // Under the form theme, so the size is read from the display the app
        // is on, never from the platform or the window width.
        builder: (BuildContext context) =>
            _scaffold(context, AppDensity.controlSize(context)),
      ),
    ),
  );

  Widget _scaffold(BuildContext context, double target) {
    return Scaffold(
      drawer: Drawer(
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
        child: SafeArea(
          child: _MobileFlyout(
            controller: controller,
            accountController: accountController,
            target: target,
          ),
        ),
      ),
      appBar: AppBar(
        leadingWidth: target + 8,
        leading: Builder(
          builder: (BuildContext context) => Align(
            child: AppIconButton(
              tooltip: context.tr('nav.openMenu', 'Open navigation menu'),
              onPressed: Scaffold.of(context).openDrawer,
              icon: FluentIcons.navigation_24_regular,
              size: AppIconButtonSize.compact,
              minTouchTarget: target,
              iconSize: target > AppDensity.control ? 24 : 20,
            ),
          ),
        ),
        title: const Text('Subconscious'),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: AppStatusDot(
              status: switch (controller.connectionStatus) {
                EngineConnectionStatus.connected => AppStatus.connected,
                EngineConnectionStatus.connecting => AppStatus.connecting,
                EngineConnectionStatus.disconnected => AppStatus.disconnected,
              },
            ),
          ),
        ],
      ),
      // Keeps the composer clear of the iOS home indicator and landscape
      // notch; Scaffold already shrinks the inset while the keyboard is up.
      body: SafeArea(top: false, child: _body(context, target)),
    );
  }

  Widget _body(BuildContext context, double target) {
    // The chat panel is shown for both the chat and threads sections. Threads
    // is only a flyout list; when the flyout closes without a selection the
    // chat panel is still visible underneath. All other sections show the
    // main panel.
    if (controller.selectedSection != DashboardSection.chat &&
        controller.selectedSection != DashboardSection.threads &&
        controller.pendingToolApproval == null &&
        controller.pendingOAuth == null &&
        controller.pendingCredential == null) {
      return DashboardMainPanel(
        controller: controller,
        accountController: accountController,
      );
    }
    final EngineLlmProvider? provider = controller.chatProvider;
    // No local engine on this device and nothing loaded yet: sign in directly
    // to the server. Once content has loaded it always stays visible.
    final HiveRuntime? server = accountController.serverRuntime;
    if (provider == null &&
        server != null &&
        !accountController.isAuthenticated &&
        !controller.isConnected &&
        !controller.isLoading) {
      return AccountPanel(controller: accountController);
    }
    // The composer is never hidden: while nothing is loaded (or loading
    // failed) the panel is shown with a disabled composer and the reason in a
    // popup above it.
    {
      final bool loading = controller.isLoading || controller.isLoadingChat;
      final bool hasProvider = provider != null;
      return EngineChatPanel(
        key: ValueKey<int>(controller.chatSessionVersion),
        provider: provider ?? controller.fallbackChatProvider,
        isComposerEnabled: hasProvider && controller.isConnected,
        errorMessage: loading && !hasProvider
            ? null
            : controller.chatError ??
                  (hasProvider
                      ? null
                      : controller.error ??
                            context.tr(
                              'dashboard.chat.selectWorkspace',
                              'Select a workspace to start chatting.',
                            )),
        greetingName: accountController.greetingName,
        agents: controller.agents,
        minTouchTarget: target,
        onOpenDevices: controller.openAccountShortcut,
        workspace: controller.threadsWorkspace,
        activeFile: controller.activeFileReference == null
            ? null
            : ChatFileReference(
                rootIndex: controller.activeFileReference!.rootIndex,
                path: controller.activeFileReference!.path,
              ),
        thread: controller.selectedThread,
        onCreateThread: controller.beginThreadDraft,
        onMaterializeThreadDraft: controller.materializeThreadDraft,
        onUpdateThreadDraft: controller.updateThreadDraft,
        onRefreshActiveFile: controller.refreshOpenFile,
        onShowToolChanges: controller.showToolCallChanges,
        siteAccessOrigin: controller.pendingSiteAccessOrigin,
        onAllowSiteAccess: () => unawaited(controller.allowSiteAccess()),
        onDeclineSiteAccess: controller.declineSiteAccess,
        toolApproval: controller.pendingToolApproval,
        onToolApproval: (bool approved) =>
            unawaited(controller.respondToToolApproval(approved)),
        onToolApprovalAlways: () =>
            unawaited(controller.respondToToolApproval(true, remember: true)),
        oauth: controller.pendingOAuth,
        onOAuthOpen: () => unawaited(controller.openOAuthSignIn()),
        onOAuthPaste: (String pasted) =>
            unawaited(controller.completeOAuthFromPaste(pasted)),
        onOAuthCancel: () => unawaited(controller.cancelOAuth()),
        oauthError: controller.oauthError == null
            ? null
            : describeChatError(controller.oauthError!),
        credential: controller.pendingCredential,
        credentialLogo: engineLogoImage(
          controller.repository?.rest,
          controller.pendingCredential?.logoUrl,
        ),
        isSubmittingCredential: controller.isSubmittingCredential,
        onCredentialSubmit: (String secret, String? username) => unawaited(
          controller.submitCredential(secret, username: username),
        ),
        onCredentialCancel: () => unawaited(controller.cancelCredential()),
        credentialError: controller.credentialError == null
            ? null
            : describeChatError(controller.credentialError!),
        onUpdateThread:
            ({
              required ThreadInfo thread,
              String? title,
              String? defaultModelId,
              String? toolsConfig,
              required bool clearToolsConfig,
            }) => controller.updateThreadSettings(
              thread: thread,
              title: title,
              defaultModelId: defaultModelId,
              toolsConfig: toolsConfig,
              clearToolsConfig: clearToolsConfig,
            ),
        title: controller.selectedThread?.title ?? controller.pendingDraftTitle,
        draftToolsConfig: controller.pendingDraftToolsConfig,
        executors: controller.executors,
        threadsListBuilder: (double edgePadding) => ThreadsList(
          controller: controller,
          minTouchTarget: target,
          edgePadding: edgePadding,
        ),
        threadsListVisible: controller.threadsListVisible,
        onToggleThreadsList: () =>
            controller.setThreadsListVisible(!controller.threadsListVisible),
      );
    }
  }
}

final class _MobileFlyout extends StatelessWidget {
  const _MobileFlyout({
    required this.controller,
    required this.accountController,
    required this.target,
  });

  final DashboardController controller;
  final AccountController accountController;

  /// Height and width of the flyout's buttons and rows.
  final double target;

  void _selectSection(DashboardSection section) {
    unawaited(controller.activateSection(section));
  }

  void _selectAccount() {
    controller.openAccountShortcut();
  }

  Widget _menuButton(
    BuildContext context, {
    required IconData icon,
    required IconData selectedIcon,
    required String label,
    required DashboardSection section,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: FlyoutNavButton(
      icon: icon,
      selectedIcon: selectedIcon,
      label: label,
      height: target,
      // The chat page keeps Threads lit: it is only reached by opening a
      // thread from the Threads list, so the menu never goes blank.
      selected: controller.flyoutSection == section,
      onPressed: () {
        _selectSection(section);
        // The chat page has no list to pick from: show it.
        if (section == DashboardSection.chat) Navigator.of(context).pop();
      },
    ),
  );

  Widget _pluginButton(BuildContext context, PluginEntry plugin) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: FlyoutNavButton(
      icon: FluentIcons.puzzle_piece_24_regular,
      selectedIcon: FluentIcons.puzzle_piece_24_filled,
      label: plugin.name.trim().isNotEmpty ? plugin.name : plugin.pluginId,
      height: target,
      selected:
          controller.selectedSection == DashboardSection.plugins &&
          controller.selectedPluginUuid == plugin.uuid,
      onPressed: () {
        controller.selectPlugin(plugin.uuid);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Divider divider = Divider(
      height: 1,
      thickness: 1,
      color: colors.outlineVariant,
    );
    return ColoredBox(
      color: colors.surface,
      child: Column(
        children: <Widget>[
          AppFlyoutHeader(
            title: 'Subconscious',
            logo: SvgPicture.asset(
              'windows/runner/resources/icon_title.svg',
              colorFilter: ColorFilter.mode(colors.onSurface, BlendMode.srcIn),
              semanticsLabel: context.tr(
                'dashboard.caption.logo',
                'Subconscious logo',
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Column(
              children: <Widget>[
                _menuButton(
                  context,
                  icon: FluentIcons.apps_24_regular,
                  selectedIcon: FluentIcons.apps_24_filled,
                  label: context.tr('nav.workspaces', 'Workspaces'),
                  section: DashboardSection.workspaces,
                ),
                _menuButton(
                  context,
                  icon: FluentIcons.chat_multiple_24_regular,
                  selectedIcon: FluentIcons.chat_multiple_24_filled,
                  label: context.tr('nav.threads', 'Threads'),
                  section: DashboardSection.threads,
                ),
                _menuButton(
                  context,
                  icon: FluentIcons.bot_24_regular,
                  selectedIcon: FluentIcons.bot_24_filled,
                  label: context.tr('nav.agents', 'Agents'),
                  section: DashboardSection.agents,
                ),
                _menuButton(
                  context,
                  icon: FluentIcons.document_copy_24_regular,
                  selectedIcon: FluentIcons.document_copy_24_filled,
                  label: context.tr('nav.files', 'Files'),
                  section: DashboardSection.files,
                ),
                // Installed plugins each get their own entry, like the rail
                // icons on larger layouts.
                for (final PluginEntry plugin in <PluginEntry>[
                  for (final PluginEntry entry in controller.settings.plugins)
                    if (entry.enabled && entry.valid) entry,
                ])
                  _pluginButton(context, plugin),
              ],
            ),
          ),
          divider,
          Expanded(
            // Threads (and the chat page it leads to) show the thread list;
            // every other section shows its context panel. Using flyoutSection
            // keeps the list in view when the flyout is reopened on the chat
            // page, matching the lit Threads item.
            child: controller.flyoutSection == DashboardSection.threads
                ? ThreadsList(
                    controller: controller,
                    minTouchTarget: target,
                    onThreadSelected: () async {
                      await controller.activateSection(DashboardSection.chat);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                  )
                : ContextPanel(
                    screen: controller.selectedSection,
                    controller: controller,
                    minTouchTarget: target,
                    onSelection: () => Navigator.of(context).pop(),
                  ),
          ),
          divider,
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: <Widget>[
                AppIconButton(
                  icon: FluentIcons.settings_24_regular,
                  selectedIcon: FluentIcons.settings_24_filled,
                  tooltip: context.tr('nav.settings', 'Settings'),
                  selected:
                      controller.selectedSection == DashboardSection.settings &&
                      !controller.accountShortcutSelected,
                  onPressed: () => _selectSection(DashboardSection.settings),
                  minTouchTarget: target,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AnimatedBuilder(
                    animation: accountController,
                    builder: (BuildContext context, Widget? child) =>
                        FlyoutNavButton(
                          icon: FluentIcons.person_24_regular,
                          selectedIcon: FluentIcons.person_24_filled,
                          label: accountController.sidebarTooltip,
                          height: target,
                          selected:
                              controller.selectedSection ==
                                  DashboardSection.settings &&
                              controller.accountShortcutSelected,
                          onPressed: _selectAccount,
                        ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
