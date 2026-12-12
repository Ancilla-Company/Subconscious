import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';

import '../../app_client.dart';
import '../dashboard/controller/dashboard_controller.dart';
import '../diagnostics/gui_log.dart';
import 'island_placement.dart';
import 'island_platform.dart';
import 'meeting_controller.dart';
import 'meeting_island_controller.dart';

/// The island on the desktop app: follows the engine's `meeting.state` frames
/// and shows the floating meeting recorder while a meeting is detected,
/// recorded, saved or failed.
///
/// Started once from `main()`. Everything it needs from the dashboard is its
/// connection and its settings; the dashboard only offers the one hook
/// [DashboardController.onEngineSocket].
final class MeetingIsland {
  MeetingIsland._({
    required this.dashboard,
    required this.meeting,
    required this.controller,
  });

  /// True for the installed Windows, macOS and Linux apps. Phones have the
  /// Android overlay instead; the web page and the browser extension cannot
  /// float over other windows.
  static bool get isSupported =>
      !kIsWeb &&
      AppClient.kind == AppClientKind.native &&
      switch (defaultTargetPlatform) {
        TargetPlatform.windows ||
        TargetPlatform.macOS ||
        TargetPlatform.linux => true,
        _ => false,
      };

  /// Starts the island for [dashboard]. [look] says how the island is
  /// themed; it is read whenever the window is shown or the settings change.
  static MeetingIsland start(
    DashboardController dashboard, {
    required IslandLook Function() look,
    IslandPlatform? platform,
  }) {
    final MeetingController meeting = MeetingController();
    final MeetingIslandController controller = MeetingIslandController(
      meeting: meeting,
      platform: platform ?? MethodChannelIslandPlatform(),
      store: SettingsIslandPlacementStore(dashboard.settings),
      look: look,
      onError: (Object error, StackTrace stack) =>
          guiLogError('The island window failed', error, stack),
    );
    final MeetingIsland island = MeetingIsland._(
      dashboard: dashboard,
      meeting: meeting,
      controller: controller,
    );
    // Hooked before the dashboard registers its tools, so a meeting that is
    // already running is reported to this client straight after it connects.
    dashboard.onEngineSocket = meeting.attach;
    dashboard.addListener(island._onDashboardChanged);
    dashboard.settings.addListener(controller.refreshLook);
    island._onDashboardChanged();
    return island;
  }

  final DashboardController dashboard;
  final MeetingController meeting;
  final MeetingIslandController controller;

  void _onDashboardChanged() {
    switch (dashboard.connectionStatus) {
      case EngineConnectionStatus.disconnected:
        // With no engine connection Record, Stop and Dismiss cannot be sent
        // from here, and the island would only mislead.
        meeting.detach();
      case EngineConnectionStatus.connected:
        final EngineSocket? socket = dashboard.repository?.socket;
        if (socket != null) meeting.attach(socket);
      case EngineConnectionStatus.connecting:
        // A dropped connection that is being re-opened: the buttons cannot
        // send now, and the meeting may have ended meanwhile. The engine
        // reports a live meeting again once the connection is back.
        final EngineSocket? socket = dashboard.repository?.socket;
        if (socket == null || !socket.isConnected) meeting.connectionLost();
    }
  }

  void dispose() {
    dashboard.removeListener(_onDashboardChanged);
    dashboard.settings.removeListener(controller.refreshLook);
    if (dashboard.onEngineSocket == meeting.attach) {
      dashboard.onEngineSocket = null;
    }
    controller.dispose();
    meeting.dispose();
  }
}
