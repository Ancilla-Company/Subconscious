import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../hive/engine_card_view.dart';
import '../../hive/hive_runtime.dart';
import '../../settings/controller/settings_controller.dart';
import '../controller/dashboard_controller.dart';

/// Height of the custom title bar (matches the native caption height).
const double kCaptionBarHeight = 32;

/// Chip colour and text. While the engine card is (re)connecting, or the
/// local engine is still being linked, the chip is amber and never says
/// "disconnected" (AC-26).
@visibleForTesting
(AppStatus, String) captionPresentation(
  EngineConnectionStatus status,
  HiveRuntime hive,
) {
  final (AppStatus, String) base = switch (status) {
    EngineConnectionStatus.connected => (AppStatus.connected, 'connected'),
    EngineConnectionStatus.connecting => (AppStatus.connecting, 'connecting'),
    EngineConnectionStatus.disconnected => (
      AppStatus.disconnected,
      'disconnected',
    ),
  };
  if (status == EngineConnectionStatus.connected) return base;
  if (hive.linkingLocalEngine) return (AppStatus.connecting, 'starting engine');
  if (!hive.hasLocalFullNode &&
      hive.isSignedIn &&
      engineCardViewFor(hive).isConnecting) {
    return (AppStatus.connecting, 'connecting');
  }
  return base;
}

/// Logo, app name and connection status. Shared by the native and web bars.
final class CaptionTitleContent extends StatelessWidget {
  const CaptionTitleContent({
    required this.controller,
    this.runtime,
    this.compact = false,
    super.key,
  });

  /// Logo and status only, for a very narrow title bar (the chat-only window).
  final bool compact;

  final DashboardController controller;

  /// Source of the engine card state; defaults to [HiveRuntime.shared].
  final HiveRuntime? runtime;

  @override
  Widget build(BuildContext context) {
    final HiveRuntime hive = runtime ?? HiveRuntime.shared;
    return ListenableBuilder(
      listenable: hive,
      builder: (BuildContext context, Widget? child) => _content(context, hive),
    );
  }

  /// [captionPresentation] keeps the English words (tests pin them); this
  /// shows them in the language in use.
  String _statusLabel(BuildContext context, String english) =>
      switch (english) {
        'connected' => context.tr('dashboard.caption.connected', 'connected'),
        'connecting' => context.tr(
          'dashboard.caption.connecting',
          'connecting',
        ),
        'disconnected' => context.tr(
          'dashboard.caption.disconnected',
          'disconnected',
        ),
        'starting engine' => context.tr(
          'dashboard.caption.startingEngine',
          'starting engine',
        ),
        _ => english,
      };

  Widget _content(BuildContext context, HiveRuntime hive) {
    final ThemeData theme = Theme.of(context);
    final (AppStatus, String) presentation = captionPresentation(
      controller.connectionStatus,
      hive,
    );
    return Row(
      children: <Widget>[
        SizedBox.square(
          dimension: compact ? 32 : 40,
          child: Center(
            child: SvgPicture.asset(
              'windows/runner/resources/icon_title.svg',
              width: 20,
              height: 20,
              colorFilter: ColorFilter.mode(
                theme.colorScheme.onSurface,
                BlendMode.srcIn,
              ),
              semanticsLabel: context.tr(
                'dashboard.caption.logo',
                'Subconscious logo',
              ),
            ),
          ),
        ),
        if (!compact) ...<Widget>[
          const SizedBox(width: 3),
          Text('Subconscious', style: theme.textTheme.labelLarge),
        ],
        const Spacer(),
        Transform.translate(
          offset: const Offset(0, 1),
          child: AppStatusDot(
            status: presentation.$1,
            label: _statusLabel(context, presentation.$2),
          ),
        ),
        const SizedBox(width: 12),
      ],
    );
  }
}

final class PanelVisibilityControls extends StatelessWidget {
  const PanelVisibilityControls({
    required this.controller,
    required this.brightness,
  });

  final DashboardController controller;
  final Brightness brightness;

  bool _isVisible(DashboardPanel panel) => switch (panel) {
    DashboardPanel.chat => controller.chatPanelVisible,
    DashboardPanel.main => controller.mainPanelVisible,
    DashboardPanel.context => controller.effectiveContextPanelVisible,
  };

  void _toggle(DashboardPanel panel) {
    final bool visible = _isVisible(panel);
    switch (panel) {
      case DashboardPanel.chat:
        controller.updateLayoutState(chatPanelVisible: !visible);
      case DashboardPanel.main:
        controller.updateLayoutState(mainPanelVisible: !visible);
      case DashboardPanel.context:
        // A section with no context panel (a main-only plugin) can't show one.
        if (!controller.canShowContextPanel) return;
        controller.updateLayoutState(contextPanelVisible: !visible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<DashboardPanel> panels = controller.settings.panelOrder;
    // In chat-only mode the panels are hidden on purpose; the chat-only
    // button lives in [ChatOnlyCaptionButton], next to the window buttons.
    if (controller.chatOnly) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _PanelVisibilityButton(
          brightness: brightness,
          visible: _isVisible(panels[0]),
          visibleIcon: FluentIcons.panel_left_24_filled,
          hiddenIcon: FluentIcons.panel_left_24_regular,
          panelName: panels[0].name,
          onPressed: () => _toggle(panels[0]),
        ),
        _PanelVisibilityButton(
          brightness: brightness,
          visible: _isVisible(panels[1]),
          visibleIcon: FluentIcons.layout_column_three_focus_center_24_filled,
          hiddenIcon: FluentIcons.layout_column_three_24_regular,
          panelName: panels[1].name,
          onPressed: () => _toggle(panels[1]),
        ),
        _PanelVisibilityButton(
          brightness: brightness,
          visible: _isVisible(panels[2]),
          visibleIcon: FluentIcons.panel_right_24_filled,
          hiddenIcon: FluentIcons.panel_right_24_regular,
          panelName: panels[2].name,
          onPressed: () => _toggle(panels[2]),
        ),
      ],
    );
  }
}

/// Toggles the small always-on-top chat window. Sits just left of the window
/// buttons so it stays put when the other caption buttons hide in chat-only.
final class ChatOnlyCaptionButton extends StatelessWidget {
  const ChatOnlyCaptionButton({
    required this.controller,
    required this.brightness,
  });

  final DashboardController controller;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    if (!controller.supportsChatOnly) return const SizedBox.shrink();
    return _PanelVisibilityButton(
      brightness: brightness,
      visible: controller.chatOnly,
      visibleIcon: FluentIcons.chat_24_filled,
      hiddenIcon: FluentIcons.chat_24_regular,
      panelName: 'chat only',
      tooltip: controller.chatOnly
          ? context.tr(
              'dashboard.caption.backToFullWindow',
              'Back to the full window',
            )
          : context.tr(
              'dashboard.caption.chatOnlyOnTop',
              'Chat only, always on top',
            ),
      onPressed: () => unawaited(controller.setChatOnly(!controller.chatOnly)),
    );
  }
}

final class _PanelVisibilityButton extends StatelessWidget {
  const _PanelVisibilityButton({
    required this.brightness,
    required this.visible,
    required this.visibleIcon,
    required this.hiddenIcon,
    required this.panelName,
    required this.onPressed,
    this.tooltip,
  });

  final String? tooltip;
  final Brightness brightness;
  final bool visible;
  final IconData visibleIcon;
  final IconData hiddenIcon;
  final String panelName;
  final VoidCallback onPressed;

  String _panelLabel(BuildContext context) => switch (panelName) {
    'chat' => context.tr('dashboard.caption.panelChat', 'chat'),
    'main' => context.tr('dashboard.caption.panelMain', 'main'),
    'context' => context.tr('dashboard.caption.panelContext', 'context'),
    'chat only' => context.tr('dashboard.caption.panelChatOnly', 'chat only'),
    _ => panelName,
  };

  @override
  Widget build(BuildContext context) {
    final String shownName = _panelLabel(context);
    final Color foreground = brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    final Color hoverColor = brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);
    return Tooltip(
      message:
          tooltip ??
          (visible
              ? context.tr(
                  'caption.hidePanel',
                  'Hide {panel} panel',
                  args: <String, Object?>{'panel': shownName},
                )
              : context.tr(
                  'caption.showPanel',
                  'Show {panel} panel',
                  args: <String, Object?>{'panel': shownName},
                )),
      child: Semantics(
        button: true,
        toggled: visible,
        label: context.tr(
          'caption.panel',
          '{panel} panel',
          args: <String, Object?>{'panel': shownName},
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            hoverColor: hoverColor,
            focusColor: hoverColor,
            highlightColor: hoverColor,
            child: SizedBox(
              width: 42,
              height: kCaptionBarHeight,
              child: Icon(
                visible ? visibleIcon : hiddenIcon,
                size: 18,
                color: visible
                    ? foreground
                    : foreground.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class ThreadWorkspaceCaptionPicker extends StatelessWidget {
  const ThreadWorkspaceCaptionPicker({
    required this.controller,
    required this.brightness,
  });

  final DashboardController controller;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    final Color foreground = brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    final String label =
        controller.threadsWorkspace?.name ??
        context.tr('caption.allWorkspaces', 'All workspaces');
    final String activeUuid = controller.threadsWorkspace?.uuid ?? '';
    // Same hover, focus and pressed feedback as the panel toggle buttons: the
    // caption bar is not a Material, so the trigger brings its own surface and
    // the popup button's ink takes these colours.
    final Color hoverColor = brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);
    return Material(
      color: Colors.transparent,
      child: Theme(
        data: Theme.of(context).copyWith(
          hoverColor: hoverColor,
          focusColor: hoverColor,
          highlightColor: hoverColor,
        ),
        child: _picker(context, label, activeUuid, foreground),
      ),
    );
  }

  Widget _picker(
    BuildContext context,
    String label,
    String activeUuid,
    Color foreground,
  ) {
    return SizedBox(
      width: 180,
      child: AppPickerButton<String>(
        icon: FluentIcons.folder_20_regular,
        label: label,
        tooltip: context.tr(
          'caption.activeWorkspace',
          'Active Workspace: {name}',
          args: <String, Object?>{'name': label},
        ),
        foreground: foreground,
        height: kCaptionBarHeight,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        enabled: controller.isConnected && controller.workspaces.isNotEmpty,
        onSelected: (String uuid) {
          if (uuid.isEmpty) {
            unawaited(controller.selectThreadWorkspace(null));
            return;
          }
          for (final workspace in controller.workspaces) {
            if (workspace.uuid == uuid) {
              unawaited(controller.selectThreadWorkspace(workspace));
              return;
            }
          }
        },
        items: <AppMenuItem<String>>[
          AppMenuItem<String>(
            value: '',
            label: context.tr('caption.allWorkspaces', 'All workspaces'),
            icon: FluentIcons.apps_20_regular,
            selected: activeUuid.isEmpty,
          ),
          for (final workspace in controller.workspaces)
            AppMenuItem<String>(
              value: workspace.uuid,
              label: workspace.name,
              icon: FluentIcons.folder_20_regular,
              selected: activeUuid == workspace.uuid,
            ),
        ],
      ),
    );
  }
}