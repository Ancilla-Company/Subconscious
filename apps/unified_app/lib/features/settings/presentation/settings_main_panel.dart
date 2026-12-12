import 'dart:async';

import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../../app_client.dart';
import '../../account/account_controller.dart';
import '../../account/presentation/account_panel.dart';
import '../../android_automation/android_automation_controller.dart';
import '../../android_automation/android_automation_settings.dart';
import '../../connection/engine_bootstrap.dart';
import '../../connection/engine_connection_resolver.dart';
import '../../dashboard/controller/dashboard_controller.dart';
import 'language_setting.dart';
import '../../chat/input_mode_visuals.dart';
import '../../plugins/presentation/plugin_view.dart';
import '../../voice/dictation_shortcut.dart';
import '../../voice/floating/floating_voice_controller.dart';
import '../../connections/engine_logo.dart';
import '../controller/settings_controller.dart';

part 'connections_settings_page.dart';

final class SettingsMainPanel extends StatelessWidget {
  const SettingsMainPanel({
    required this.controller,
    required this.dashboardController,
    required this.accountController,
    super.key,
  });

  final DashboardSettingsController controller;
  final DashboardController dashboardController;
  final AccountController accountController;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (BuildContext context, Widget? child) => Theme(
      data: appFormTheme(context),
      child: SizedBox.expand(
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surface,
          child: switch (controller.activePage) {
            SettingsPage.general => _GeneralSettingsPage(
              controller: controller,
              dashboardController: dashboardController,
            ),
            SettingsPage.models => _ModelsSettingsPage(controller: controller),
            SettingsPage.tools => _ToolsSettingsPage(controller: controller),
            SettingsPage.connections => _ConnectionsSettingsPage(
              controller: controller,
            ),
            SettingsPage.skills => _SkillsSettingsPage(controller: controller),
            SettingsPage.plugins => _PluginsSettingsPage(controller: controller),
            SettingsPage.account => AccountPanel(
              controller: accountController,
              lanAccess: _supportsRemoteEngineConnection
                  ? null
                  : _LanAccessSection(token: controller.joiningToken),
            ),
            SettingsPage.about => const _AboutSettingsPage(),
          },
        ),
      ),
    ),
  );
}

final class _SettingsBody extends StatelessWidget {
  const _SettingsBody({required this.title, required this.children});

  /// The page title, shown in the shared [AppPanelHeader] fixed above the
  /// scrolling body (flush to the content edge, no side padding).
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      // The header and the body share the same 24 dp side inset and 750-wide
      // centred column, so the title lines up with the content at any width
      // (flush to the column, not the panel edge). The header's own vertical
      // space comes from AppPanelHeader, so no extra top padding here.
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 750),
            child: AppPanelHeader(title: title, horizontalPadding: 0),
          ),
        ),
      ),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 750),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

final class _GeneralSettingsPage extends StatelessWidget {
  const _GeneralSettingsPage({
    required this.controller,
    required this.dashboardController,
  });

  final DashboardSettingsController controller;
  final DashboardController dashboardController;

  static const List<String> _modes = <String>['Device', 'Light', 'Dark'];
  static const List<String> _sidebarPositions = <String>['Left', 'Right'];
  static const List<String> _panelConfigurations = <String>[
    'Context · Chat · Main',
    'Context · Main · Chat',
    'Chat · Context · Main',
    'Chat · Main · Context',
    'Main · Context · Chat',
    'Main · Chat · Context',
  ];

  /// What the pickers show for each stored option value. The stored values
  /// stay English (`Light`, `Left`): only the text on screen is translated.
  Map<String, String> _optionLabels(BuildContext context) {
    final Map<String, String> labels = <String, String>{
      'Device': context.tr('settings.option.device', 'Device'),
      'Light': context.tr('settings.option.light', 'Light'),
      'Dark': context.tr('settings.option.dark', 'Dark'),
      'Default': context.tr('settings.option.default', 'Default'),
      'Blue': context.tr('settings.option.blue', 'Blue'),
      'Purple': context.tr('settings.option.purple', 'Purple'),
      'Green': context.tr('settings.option.green', 'Green'),
      'Orange': context.tr('settings.option.orange', 'Orange'),
      'Red': context.tr('settings.option.red', 'Red'),
      'Left': context.tr('settings.option.left', 'Left'),
      'Right': context.tr('settings.option.right', 'Right'),
    };
    final String contextWord = context.tr('settings.option.context', 'Context');
    final String chatWord = context.tr('settings.option.chat', 'Chat');
    final String mainWord = context.tr('settings.option.main', 'Main');
    for (final String option in _panelConfigurations) {
      labels[option] = option
          .replaceAll('Context', contextWord)
          .replaceAll('Chat', chatWord)
          .replaceAll('Main', mainWord);
    }
    return labels;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: dashboardController,
    builder: (BuildContext context, Widget? child) {
      final bool engineAway =
          dashboardController.connectionStatus ==
          EngineConnectionStatus.disconnected;
      return _SettingsBody(
        title: context.tr('settings.general.title', 'General Settings'),
        children: <Widget>[
          if (_supportsRemoteEngineConnection) ...<Widget>[
            AppFieldLabel(
              context.tr('settings.general.engineConnection', 'Engine Connection'),
            ),
            _RemoteEngineConnectionForm(controller: dashboardController),
          ],
          // Fixed height so the form does not jump while a load runs.
          SizedBox(
            height: 4,
            child: controller.isLoadingGeneral && !engineAway
                ? const LinearProgressIndicator()
                : null,
          ),
          if (engineAway)
            _EngineStatusBanner(
              message: context.tr(
                'settings.general.engineNotConnected',
                'Engine not connected.',
              ),
              detail: _engineProblemText(dashboardController.error),
              onRetry: dashboardController.retryEngineStart,
            )
          else if (controller.generalError case final Object error)
            _EngineStatusBanner(
              message: context.tr(
                'settings.general.loadFailed',
                'Settings could not be loaded.',
              ),
              detail: _engineProblemText(error),
              onRetry: controller.retryGeneral,
            ),
          if (controller.hasPendingGeneral)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                context.tr(
                  'settings.general.pending',
                  'Changes are applied here and will be saved when the engine '
                      'connects.',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ..._fields(context, engineAway),
        ],
      );
    },
  );

  List<Widget> _fields(BuildContext context, bool engineAway) => <Widget>[
    AppDropdown(
      label: context.tr('settings.general.mode', 'Mode'),
      value: controller.modeValue,
      options: _modes,
      optionLabels: _optionLabels(context),
      onChanged: (String value) => controller.updateGeneralSetting(
        DashboardSettingsController.modeKey,
        value,
      ),
    ),
    AppDropdown(
      label: context.tr('settings.general.colourTheme', 'Colour Theme'),
      value: controller.colourThemeValue,
      // Built-in themes, then the custom ones the assistant made (there is
      // no screen to make one: ask the assistant).
      options: controller.colourThemeOptions,
      optionLabels: _optionLabels(context),
      onChanged: controller.selectColourTheme,
    ),
    const LanguageSetting(),
    // Sidebar position and panel configuration are desktop/web layout
    // controls; they do not apply on mobile or the browser extension and only
    // confuse those users, so they are shown only where the layout exists.
    if (AppClient.showsLayoutSettings) ...<Widget>[
      AppDropdown(
        label: context.tr('settings.general.sidebarPosition', 'Sidebar position'),
        value: controller.sidebarPositionValue,
        options: _sidebarPositions,
        optionLabels: _optionLabels(context),
        onChanged: (String value) => controller.updateGeneralSetting(
          DashboardSettingsController.sidebarPositionKey,
          value,
        ),
      ),
      AppDropdown(
        label: context.tr('settings.general.panelConfiguration', 'Panel configuration'),
        value: controller.panelConfigurationValue,
        options: _panelConfigurations,
        optionLabels: _optionLabels(context),
        onChanged: (String value) => controller.updateGeneralSetting(
          DashboardSettingsController.panelConfigurationKey,
          value,
        ),
      ),
    ],
    // Engine-wide: how often a failing tool call is retried. Never stops the agent.
    AppSectionHeading(title: context.tr('settings.general.agent', 'Agent')),
    AppDropdown(
      key: const ValueKey<String>('tool-retry-limit'),
      label: context.tr('settings.general.toolRetryLimit', 'Tool retry limit'),
      value: '${controller.toolRetryLimit}',
      options: <String>[
        for (int n = 0; n <= DashboardSettingsController.maxToolRetryLimit; n++)
          '$n',
      ],
      enabled: !engineAway,
      onChanged: (String value) =>
          controller.setToolRetryLimit(int.parse(value)),
    ),
    Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Text(
        context.tr(
          'settings.general.toolRetryHelp',
          'How many times the agent may retry a tool call that failed before it '
              'gets the error and chooses another way. Reaching the limit never '
              'stops the agent. Default 3.',
        ),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ),
    if (controller.toolRetryLimitError case final Object error)
      AppFormError(
        error: context.tr(
          'settings.general.toolRetryError',
          'Could not save the tool retry limit: {error}',
          args: <String, Object?>{'error': error},
        ),
      ),
    // The floating hold-to-talk button over other apps: Android only.
    if (dashboardController.floatingVoice case final FloatingVoiceController
        voice)
      _FloatingVoiceSettings(
        voice: voice,
        settings: controller,
        sides: _sidebarPositions,
      ),
    // AI device control through the accessibility service: Android only.
    if (dashboardController.localTools
            .providerOfType<AndroidAutomationController>()
        case final AndroidAutomationController automation)
      AndroidAutomationSettings(controller: automation),
    if (!_supportsRemoteEngineConnection) ...<Widget>[
      AppFieldLabel(context.tr('settings.general.dataFolder', 'Data Folder')),
      const _DataDirectoryField(),
    ],
  ];
}

/// The floating voice button: on/off, where it sits, and what is missing
/// (a speech-to-text model, the "display over other apps" permission or the
/// microphone) when it cannot be shown.
final class _FloatingVoiceSettings extends StatefulWidget {
  const _FloatingVoiceSettings({
    required this.voice,
    required this.settings,
    required this.sides,
  });

  final FloatingVoiceController voice;
  final DashboardSettingsController settings;
  final List<String> sides;

  @override
  State<_FloatingVoiceSettings> createState() => _FloatingVoiceSettingsState();
}

final class _FloatingVoiceSettingsState extends State<_FloatingVoiceSettings> {
  @override
  void initState() {
    super.initState();
    // A speech model may have been added since the list was loaded.
    unawaited(widget.voice.refreshModels());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.voice,
    builder: (BuildContext context, Widget? child) {
      final FloatingVoiceController voice = widget.voice;
      final bool available = voice.speechAvailable;
      final bool on = voice.enabled;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppSwitchTile(
            title: context.tr(
              'settings.general.floatingVoice.title',
              'Floating voice button',
            ),
            subtitle: available || !voice.modelsLoaded
                ? context.tr(
                    'settings.general.floatingVoice.help',
                    'A button over every app. Hold it to talk to Subconscious; '
                        'release to send. Drag away before releasing to cancel.',
                  )
                : context.tr(
                    'settings.general.floatingVoice.needsModel',
                    'Needs a speech-to-text model. Add one under Models › Audio.',
                  ),
            value: on && available,
            onChanged: available
                ? (bool value) => unawaited(voice.setEnabled(value))
                : null,
          ),
          if (on && available) ...<Widget>[
            if (voice.hasOverlayPermission == false) ...<Widget>[
              AppFormError(
                error: context.tr(
                  'settings.general.floatingVoice.overlayNeeded',
                  'Allow Subconscious to display over other apps to show '
                      'the button.',
                ),
              ),
              AppButtonRow(
                children: <Widget>[
                  FilledButton(
                    onPressed: () => unawaited(voice.openOverlaySettings()),
                    child: Text(
                      context.tr(
                        'settings.general.floatingVoice.allowOverlay',
                        'Allow display over other apps',
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (voice.problem case final String problem)
              AppFormError(error: problem),
            AppDropdown(
              label: context.tr(
                'settings.general.floatingVoice.position',
                'Floating voice button position',
              ),
              value: widget.settings.voiceButtonSideValue,
              options: widget.sides,
              optionLabels: <String, String>{
                'Left': context.tr('settings.option.left', 'Left'),
                'Right': context.tr('settings.option.right', 'Right'),
              },
              onChanged: (String value) => widget.settings.updateGeneralSetting(
                DashboardSettingsController.voiceButtonSideKey,
                value,
              ),
            ),
          ],
        ],
      );
    },
  );
}

/// The dictation model: a small English speech-to-text model the engine runs on
/// its own machine, chosen from a dropdown and fetched with the button beside it.
/// Models added to the engine's speech models folder by hand are listed too and
/// need no download. The icon beside each name says whether it is on this machine.
final class _AudioSettingsSection extends StatelessWidget {
  const _AudioSettingsSection({required this.controller});

  final DashboardSettingsController controller;

  static String _megabytes(int bytes) =>
      '${(bytes / (1024 * 1024)).round()} MB';

  static String _label(LocalSpeechModel model) =>
      '${model.name} · ${_megabytes(model.sizeBytes)}';

  /// Whether the model is on this machine: a tick when it is, a cloud with a
  /// down arrow when it still has to be downloaded.
  static Widget _stateIcon(BuildContext context, LocalSpeechModel model) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return model.isReady
        ? Icon(
            FluentIcons.checkmark_circle_20_filled,
            size: 18,
            color: colors.primary,
            semanticLabel: context.tr(
              'settings.audio.downloaded',
              'Downloaded',
            ),
          )
        : Icon(
            FluentIcons.cloud_arrow_down_20_regular,
            size: 18,
            color: colors.onSurfaceVariant,
            semanticLabel: context.tr(
              'settings.audio.notDownloaded',
              'Not downloaded',
            ),
          );
  }

  @override
  Widget build(BuildContext context) {
    final LocalSpeechState? state = controller.localSpeech;
    final TextStyle? note = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    if (state == null) {
      if (controller.localSpeechError != null) {
        return AppBanner(
          tone: AppBannerTone.error,
          message: context.tr(
            'settings.audio.loadFailed',
            'Audio settings could not be loaded.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: controller.loadLocalSpeech,
              child: Text(context.tr('settings.audio.retry', 'Retry')),
            ),
          ],
        );
      }
      return controller.isLoadingLocalSpeech
          ? const SizedBox(height: 4, child: LinearProgressIndicator())
          : Text(
              context.tr(
                'settings.audio.needsEngine',
                'Available when the engine is connected.',
              ),
              style: note,
            );
    }
    final LocalSpeechModel? selected = state.selected;
    final bool canDownload =
        selected != null &&
        (selected.state == LocalSpeechModelState.notInstalled ||
            selected.state == LocalSpeechModelState.error);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppFieldLabel(
          context.tr('settings.audio.dictationModel', 'Dictation model'),
        ),
        AppFieldRow(
          field: AppDropdownField<String?>(
            value: selected?.id,
            items: <DropdownMenuItem<String?>>[
              DropdownMenuItem<String?>(
                value: null,
                child: Text(context.tr('settings.audio.off', 'Off')),
              ),
              for (final LocalSpeechModel model in state.models)
                DropdownMenuItem<String?>(
                  value: model.id,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _stateIcon(context, model),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          _label(model),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            onChanged: controller.selectLocalSpeech,
          ),
          actions: <Widget>[
            // Disabled while a download runs; the progress bar below shows it.
            AppIconButton(
              outlined: true,
              tooltip: context.tr(
                'settings.audio.downloadModel',
                'Download model',
              ),
              icon: FluentIcons.arrow_download_20_regular,
              onPressed: canDownload
                  ? () => controller.downloadLocalSpeech(selected.id)
                  : null,
            ),
          ],
        ),
        // The progress bar exists only while the model is being fetched.
        if (selected != null && selected.isBusy) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          selected.state == LocalSpeechModelState.downloading
              ? LinearProgressIndicator(value: selected.progress)
              : const LinearProgressIndicator(),
          const SizedBox(height: AppSpacing.row),
          AppButtonRow(
            children: <Widget>[
              Text(
                selected.state == LocalSpeechModelState.downloading
                    ? context.tr(
                        'settings.audio.downloading',
                        'Downloading {percent}%',
                        args: <String, Object?>{
                          'percent': (selected.progress * 100).round(),
                        },
                      )
                    : context.tr('settings.audio.unpacking', 'Unpacking…'),
              ),
              TextButton(
                onPressed: () => controller.removeLocalSpeech(selected.id),
                child: Text(context.tr('settings.audio.cancel', 'Cancel')),
              ),
            ],
          ),
        ],
        if (selected != null &&
            selected.state == LocalSpeechModelState.error) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          AppBanner(
            tone: AppBannerTone.error,
            message:
                selected.error ??
                context.tr(
                  'settings.audio.downloadFailed',
                  'The download failed.',
                ),
          ),
        ],
        const SizedBox(height: AppSpacing.row),
        Text(
          selected == null
              ? context.tr(
                  'settings.audio.chooseModel',
                  'Choose a model, then download it, to dictate without a cloud '
                      'service. Recordings stay on this device.',
                )
              : context.tr(
                  'settings.audio.modelDescription',
                  '{description} Recordings stay on this device.',
                  args: <String, Object?>{
                    'description': selected.description,
                  },
                ),
          style: note,
        ),
        if (state.directory != null) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          Text(
            context.tr(
              'settings.audio.modelsFolder',
              'Models you add to {folder} appear here automatically.',
              args: <String, Object?>{'folder': state.directory},
            ),
            style: note,
          ),
        ],
        if (controller.localSpeechError != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.row),
            child: AppFormError(
              error: _engineProblemText(controller.localSpeechError),
            ),
          ),
      ],
    );
  }
}

/// The dictation shortcut on the Audio page (desktop only): it always works
/// in Subconscious; with the switch on the engine also watches it in every
/// other app. Greyed out, with the reason, where the keyboard cannot be
/// watched.
final class _DictationShortcutSection extends StatelessWidget {
  const _DictationShortcutSection({required this.controller});

  final DashboardSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final DictationShortcutSettings? settings = controller.dictationShortcut;
    final bool available = settings?.available ?? false;
    final String keys = settings?.shortcut ?? DictationShortcut.label;
    final bool canChange =
        settings != null &&
        !controller.isSavingDictationShortcut &&
        (available || settings.enabled);
    final String? reason = settings == null || available
        ? null
        : settings.reason;
    return Column(
      key: const ValueKey<String>('dictation-shortcut-settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppFieldLabel(
          context.tr('settings.audio.shortcut.label', 'Dictation shortcut'),
        ),
        Tooltip(
          message: available
              ? context.tr(
                  'settings.audio.shortcut.tooltip',
                  'Use {keys} in every app, not only in Subconscious',
                  args: <String, Object?>{'keys': keys},
                )
              : (reason ??
                    context.tr(
                      'settings.audio.shortcut.loading',
                      'Loading the shortcut setting',
                    )),
          child: AppSwitchTile(
            title: context.tr(
              'settings.audio.shortcut.title',
              'Use {keys} in every app',
              args: <String, Object?>{'keys': keys},
            ),
            subtitle: context.tr(
              'settings.audio.shortcut.help',
              'Press {keys} to start dictating and again to send, or hold '
                  'it and let go to send. In Subconscious it always works; with '
                  'this on it works in other apps too, and what you say is sent '
                  'to the open chat. Subconscious then watches the keyboard for '
                  'this shortcut only.',
              args: <String, Object?>{'keys': keys},
            ),
            value: settings?.enabled ?? false,
            onChanged: canChange
                ? (bool value) =>
                      unawaited(controller.setDictationShortcutEnabled(value))
                : null,
          ),
        ),
        if (reason != null) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          Text(
            reason,
            key: const ValueKey<String>('dictation-shortcut-reason'),
            style: note,
          ),
        ],
        if (controller.dictationShortcutError case final String problem) ...<
          Widget
        >[
          const SizedBox(height: AppSpacing.row),
          AppFormError(error: problem),
        ],
      ],
    );
  }
}

/// The meeting note taker on the Audio page: detects meetings, asks before
/// taking notes, transcribes them live into a folder with a summary at the
/// end. It is greyed out, with the reason, until a speech-to-text model can be
/// used (an on-device model above, or a model in the general models that can
/// transcribe).
final class _MeetingNotesSection extends StatelessWidget {
  const _MeetingNotesSection({required this.controller});

  final DashboardSettingsController controller;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final MeetingNotesSettings? settings = controller.meetingNotes;
    final bool available = settings?.available ?? false;
    // Off can always be chosen; on only when a speech model can be used.
    final bool canChange =
        settings != null &&
        !controller.isSavingMeetingNotes &&
        (available || settings.enabled);
    final String? reason = settings == null || available
        ? null
        : settings.reason ??
              context.tr(
                'settings.audio.meetings.needsModel',
                'Needs a speech-to-text model. Choose and download one above.',
              );
    return Column(
      key: const ValueKey<String>('meeting-notes-settings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // A sub heading, like "Dictation model" above; "Models" is the page heading.
        AppFieldLabel(
          context.tr('settings.audio.meetings.label', 'Meeting note taker'),
        ),
        Tooltip(
          message: available
              ? context.tr(
                  'settings.audio.meetings.tooltip',
                  'Turn the meeting note taker on or off',
                )
              : (reason ??
                    context.tr(
                      'settings.audio.meetings.loading',
                      'Loading the meeting note taker setting',
                    )),
          child: AppSwitchTile(
            title: context.tr(
              'settings.audio.meetings.title',
              'Take notes in meetings',
            ),
            subtitle: context.tr(
              'settings.audio.meetings.help',
              'Notices when a meeting app uses your microphone and asks '
                  'before it starts. What is said is transcribed live into a '
                  'file in the folder you choose, with a summary at the end. '
                  'No audio is kept.',
            ),
            value: settings?.enabled ?? false,
            onChanged: canChange
                ? (bool value) =>
                      unawaited(controller.setMeetingNotesEnabled(value))
                : null,
          ),
        ),
        if (reason != null) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          Text(
            reason,
            key: const ValueKey<String>('meeting-notes-reason'),
            style: note,
          ),
        ] else if (settings?.model case final String model) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          Text(
            context.tr(
              'settings.audio.meetings.transcribesWith',
              'Transcribes with {model}.',
              args: <String, Object?>{'model': model},
            ),
            style: note,
          ),
        ],
        if (controller.meetingNotesError case final String problem) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          AppFormError(error: problem),
        ],
        if (settings == null && controller.meetingNotesError == null)
          Text(
            context.tr(
              'settings.audio.needsEngine',
              'Available when the engine is connected.',
            ),
            style: note,
          ),
      ],
    );
  }
}

/// LAN joining and management for this computer's engine: the joining token
/// other devices need, plus the Windows firewall rule. Shown on the Account
/// page, below the account itself.
final class _LanAccessSection extends StatelessWidget {
  const _LanAccessSection({required this.token});

  final String? token;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      AppSectionHeading(
        title: context.tr('settings.lan.heading', 'LAN access'),
        topSpace: 0,
      ),
      AppFieldLabel(context.tr('settings.lan.joiningToken', 'Joining Token')),
      _JoiningTokenField(token: token),
      if (_supportsWindowsFirewall) const _WindowsFirewallSettings(),
    ],
  );
}

/// Plain-language text for an engine problem; the raw error goes to the log.
String _engineProblemText(Object? error) {
  if (error == null) {
    return trs(
      'settings.engineProblem.notRunning',
      'The Subconscious engine is not running. Press Retry to start it.',
    );
  }
  debugPrint('Engine problem: $error');
  if (error is EngineStartException) return error.message;
  if (error is StateError) return error.message;
  if (error is TimeoutException) {
    return trs(
      'settings.engineProblem.timeout',
      'The engine did not respond in time.',
    );
  }
  if (error is EngineApiException) {
    return trs(
      'settings.engineProblem.refused',
      'The engine refused the request (status {status}).',
      args: <String, Object?>{'status': error.statusCode},
    );
  }
  return trs(
    'settings.engineProblem.unreachable',
    'The engine could not be reached.',
  );
}

final class _EngineStatusBanner extends StatelessWidget {
  const _EngineStatusBanner({
    required this.message,
    required this.detail,
    required this.onRetry,
  });

  final String message;
  final String detail;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: AppBanner(
      tone: AppBannerTone.error,
      title: message,
      message: detail,
      actions: <Widget>[
        OutlinedButton(
          onPressed: () => unawaited(onRetry()),
          child: Text(context.tr('settings.audio.retry', 'Retry')),
        ),
      ],
    ),
  );
}

final bool _supportsRemoteEngineConnection =
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);
final bool _supportsWindowsFirewall =
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
const bool _preferDevEngine = bool.fromEnvironment('SUBCONSCIOUS_ENGINE_DEV');
const MethodChannel _windowsFirewallChannel = MethodChannel(
  'company.ancilla.subconscious/windows_firewall',
);

final class _WindowsFirewallSettings extends StatefulWidget {
  const _WindowsFirewallSettings();

  @override
  State<_WindowsFirewallSettings> createState() =>
      _WindowsFirewallSettingsState();
}

final class _WindowsFirewallSettingsState
    extends State<_WindowsFirewallSettings> {
  Uri? _engineEndpoint;
  String? _error;
  bool _isLoadingEndpoint = true;
  bool _isUpdating = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshEndpoint());
  }

  Future<Uri?> _refreshEndpoint() async {
    final Uri? endpoint = await discoverLocalEngineLanEndpoint(
      preferDev: _preferDevEngine,
    );
    if (mounted) {
      setState(() {
        _engineEndpoint = endpoint;
        _isLoadingEndpoint = false;
      });
    }
    return endpoint;
  }

  Future<void> _setFirewallRule(bool enabled) async {
    setState(() {
      _error = null;
      _isUpdating = true;
    });
    try {
      final Uri? endpoint = enabled ? await _refreshEndpoint() : null;
      final int? port = endpoint?.port;
      if (enabled && endpoint == null) {
        throw StateError(
          context.tr(
            'settings.firewall.noEngine',
            'No running local engine was found. Start the engine before enabling LAN access.',
          ),
        );
      }
      await _windowsFirewallChannel.invokeMethod<void>(
        'setEngineRule',
        <String, Object>{'enabled': enabled, 'port': ?port},
      );
      if (!mounted) return;
      showAppSnack(
        context,
        enabled
            ? context.tr(
                'settings.firewall.allowed',
                'Windows Firewall now allows local-subnet access on TCP {port}.',
                args: <String, Object?>{'port': port},
              )
            : context.tr(
                'settings.firewall.removed',
                'The Subconscious Engine firewall rule was removed.',
              ),
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.code == 'cancelled'
            ? context.tr(
                'settings.firewall.cancelled',
                'The Windows administrator prompt was cancelled.',
              )
            : error.message ??
                  context.tr(
                    'settings.firewall.failed',
                    'Windows could not update the firewall rule.',
                  );
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Uri? endpoint = _engineEndpoint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppFieldLabel(
          context.tr('settings.firewall.ipLabel', 'Engine IP Address'),
        ),
        _EngineConnectionValueField(
          value: endpoint?.host,
          unavailableText: _isLoadingEndpoint
              ? context.tr(
                  'settings.firewall.finding',
                  'Finding the local engine…',
                )
              : context.tr(
                  'settings.firewall.none',
                  'No running local engine detected',
                ),
          copyMessage: context.tr(
            'settings.firewall.ipCopied',
            'Engine IP address copied',
          ),
          icon: FluentIcons.globe_20_regular,
        ),
        AppFieldLabel(context.tr('settings.firewall.portLabel', 'Engine Port')),
        _EngineConnectionValueField(
          value: endpoint?.port.toString(),
          unavailableText: _isLoadingEndpoint
              ? context.tr(
                  'settings.firewall.finding',
                  'Finding the local engine…',
                )
              : context.tr(
                  'settings.firewall.none',
                  'No running local engine detected',
                ),
          copyMessage: context.tr(
            'settings.firewall.portCopied',
            'Engine port copied',
          ),
          icon: FluentIcons.plug_connected_20_regular,
        ),
        AppFieldLabel(
          context.tr('settings.firewall.accessLabel', 'Mobile and LAN Access'),
        ),
        Text(
          context.tr(
            'settings.firewall.accessHelp',
            'Allow devices on the local subnet to reach this computer’s engine. Windows will request administrator approval. The engine must also be started with --lan.',
          ),
        ),
        const SizedBox(height: 8),
        Text(
          endpoint == null
              ? context.tr(
                  'settings.firewall.noPort',
                  'No firewall port is currently available.',
                )
              : context.tr(
                  'settings.firewall.scope',
                  'Rule scope: TCP {port} · LocalSubnet · active Private/Public profile',
                  args: <String, Object?>{'port': endpoint.port},
                ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_error != null) AppFormError(error: _error!),
        const SizedBox(height: 12),
        AppButtonRow(
          children: <Widget>[
            OutlinedButton(
              onPressed: _isUpdating ? null : () => _setFirewallRule(false),
              child: Text(
                context.tr('settings.firewall.remove', 'Remove access'),
              ),
            ),
            FilledButton.icon(
              onPressed: _isUpdating || _isLoadingEndpoint || endpoint == null
                  ? null
                  : () => _setFirewallRule(true),
              icon: const Icon(FluentIcons.shield_20_regular, size: 16),
              label: Text(
                _isUpdating
                    ? context.tr(
                        'settings.firewall.waiting',
                        'Waiting for Windows…',
                      )
                    : context.tr('settings.firewall.allow', 'Allow access'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

final class _EngineConnectionValueField extends StatelessWidget {
  const _EngineConnectionValueField({
    required this.value,
    required this.unavailableText,
    required this.copyMessage,
    required this.icon,
  });

  final String? value;
  final String unavailableText;
  final String copyMessage;
  final IconData icon;

  @override
  Widget build(BuildContext context) => AppFieldRow(
    field: AppTextField(
      key: ValueKey<String?>(value),
      initialValue: value ?? unavailableText,
      readOnly: true,
      height: 32,
      prefixIcon: Icon(icon, size: 17),
    ),
    actions: <Widget>[
      AppIconButton(
        outlined: true,
        tooltip: copyMessage,
        icon: FluentIcons.copy_20_regular,
        onPressed: value == null
            ? null
            : () async {
                await Clipboard.setData(ClipboardData(text: value!));
                if (context.mounted) {
                  showAppSnack(context, copyMessage);
                }
              },
      ),
    ],
  );
}

final class _RemoteEngineConnectionForm extends StatefulWidget {
  const _RemoteEngineConnectionForm({required this.controller});

  final DashboardController controller;

  @override
  State<_RemoteEngineConnectionForm> createState() =>
      _RemoteEngineConnectionFormState();
}

final class _RemoteEngineConnectionFormState
    extends State<_RemoteEngineConnectionForm> {
  late final TextEditingController _host;
  late final TextEditingController _port;
  final TextEditingController _token = TextEditingController();
  String? _error;
  bool _isConnecting = false;

  @override
  void initState() {
    super.initState();
    _host = TextEditingController(text: widget.controller.explicitHost);
    _port = TextEditingController(text: widget.controller.explicitPort);
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _error = null;
      _isConnecting = true;
    });
    final String? error = await widget.controller.connectToRemoteEngine(
      host: _host.text,
      port: _port.text,
      token: _token.text,
    );
    if (!mounted) return;
    setState(() {
      _error = error;
      _isConnecting = false;
      if (error == null) _token.clear();
    });
    if (error == null) {
      showAppSnack(
        context,
        context.tr('settings.remote.connected', 'Connected to the engine.'),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Text(
        context.tr(
          'settings.remote.intro',
          'Connect to an engine on this Wi-Fi network. Enter the address and port shown by the engine, then its joining token.',
        ),
      ),
      AppTextField(
        label: context.tr('settings.remote.host', 'Engine host or IP address'),
        controller: _host,
        enabled: !_isConnecting,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        hintText: '192.168.1.42',
      ),
      AppTextField(
        label: context.tr('settings.remote.port', 'Engine port'),
        controller: _port,
        enabled: !_isConnecting,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.next,
        hintText: context.tr(
          'settings.remote.portHint',
          'Port shown by the engine',
        ),
      ),
      AppTextField(
        label: context.tr('settings.remote.token', 'Joining token'),
        controller: _token,
        enabled: !_isConnecting,
        autocorrect: false,
        enableSuggestions: false,
        obscureText: true,
        hintText: widget.controller.hasExplicitToken
            ? context.tr(
                'settings.remote.tokenConfigured',
                'A token is already configured',
              )
            : context.tr(
                'settings.remote.tokenHint',
                'Paste the joining token',
              ),
        helperText: widget.controller.hasExplicitToken
            ? context.tr(
                'settings.remote.tokenReuse',
                'Leave blank to reuse the configured token for this session.',
              )
            : context.tr(
                'settings.remote.tokenSession',
                'The token is retained only for this app session.',
              ),
        onSubmitted: (_) => _isConnecting ? null : _connect(),
      ),
      if (_error != null) AppFormError(error: _error!),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          onPressed: _isConnecting ? null : _connect,
          icon: const Icon(FluentIcons.plug_connected_20_regular, size: 16),
          label: Text(
            _isConnecting
                ? context.tr('settings.remote.connecting', 'Connecting…')
                : context.tr('settings.remote.connect', 'Connect'),
          ),
        ),
      ),
    ],
  );
}

/// The two kinds of model on the Models page: the general-purpose ones (chat
/// models and the like) and the speech-to-text model used for dictation.
enum _ModelsTab { general, audio }

final class _ModelsSettingsPage extends StatefulWidget {
  const _ModelsSettingsPage({required this.controller});

  final DashboardSettingsController controller;

  @override
  State<_ModelsSettingsPage> createState() => _ModelsSettingsPageState();
}

final class _ModelsSettingsPageState extends State<_ModelsSettingsPage> {
  _ModelsTab _tab = _ModelsTab.general;
  String? _expandedModelId;
  bool _isCreating = false;

  void _startCreating() {
    setState(() {
      _isCreating = true;
      _expandedModelId = null;
    });
  }

  void _toggleModel(String id) {
    setState(() {
      _isCreating = false;
      _expandedModelId = _expandedModelId == id ? null : id;
    });
  }

  void _closeEditor() {
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _expandedModelId = null;
    });
  }

  Future<void> _reload() async {
    _closeEditor();
    await widget.controller.loadModelConfigurations();
  }

  @override
  Widget build(BuildContext context) {
    final bool audio = _tab == _ModelsTab.audio;
    return _SettingsBody(
      title: context.tr('settings.models.title', 'Models'),
      children: <Widget>[
        // The tabs and the open tab's actions share one row; the actions wrap
        // under the tabs when the panel is too narrow for both.
        Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: <Widget>[
              AppSegmentedControl<_ModelsTab>(
                expand: false,
                selected: _tab,
                onChanged: (_ModelsTab tab) => setState(() => _tab = tab),
                segments: <AppSegment<_ModelsTab>>[
                  AppSegment<_ModelsTab>(
                    value: _ModelsTab.general,
                    label: context.tr('settings.models.tabGeneral', 'General'),
                  ),
                  AppSegment<_ModelsTab>(
                    value: _ModelsTab.audio,
                    label: context.tr('settings.models.tabAudio', 'Audio'),
                  ),
                ],
              ),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    // Audio: re-reads the speech models folder, so a model
                    // the user just added appears in the list.
                    onPressed: audio
                        ? widget.controller.loadLocalSpeech
                        : _reload,
                    icon: const Icon(
                      FluentIcons.arrow_clockwise_20_regular,
                      size: 16,
                    ),
                    label: Text(context.tr('settings.models.reload', 'Reload')),
                  ),
                  if (!audio)
                    FilledButton.icon(
                      onPressed: _startCreating,
                      icon: const Icon(FluentIcons.add_20_regular, size: 16),
                      label: Text(
                        context.tr(
                          'settings.models.newConfiguration',
                          'New configuration',
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (audio) ...<Widget>[
          _AudioSettingsSection(controller: widget.controller),
          if (DictationShortcut.isSupported) ...<Widget>[
            const SizedBox(height: AppSpacing.row * 2),
            _DictationShortcutSection(controller: widget.controller),
          ],
          const SizedBox(height: AppSpacing.row * 2),
          _MeetingNotesSection(controller: widget.controller),
        ] else
          ..._generalChildren(),
      ],
    );
  }

  /// The model configurations for chat and other general-purpose models.
  List<Widget> _generalChildren() {
    final bool expandedModelExists = widget.controller.modelConfigurations.any(
      (ModelConfiguration configuration) =>
          configuration.id == _expandedModelId,
    );
    final bool hasOpenEditor = _isCreating || expandedModelExists;
    return <Widget>[
      Text(
        context.tr(
          'settings.models.intro',
          'Configurations are stored encrypted by the local engine. Saved API keys are never returned to this app.',
        ),
      ),
      if (widget.controller.isLoadingModels) const LinearProgressIndicator(),
      if (!hasOpenEditor && widget.controller.modelsError != null)
        AppFormError(error: widget.controller.modelsError!),
      if (!widget.controller.isLoadingModels &&
          widget.controller.modelConfigurations.isEmpty &&
          !_isCreating)
        AppEmptyMessage(
          context.tr(
            'settings.models.empty',
            'No model configurations yet. Add one to get started.',
          ),
        ),
      if (_isCreating)
        _SettingsExpansionCard(
          title: context.tr(
            'settings.models.newConfiguration',
            'New configuration',
          ),
          subtitle: context.tr(
            'settings.models.newSubtitle',
            'Configure a model provider and model',
          ),
          trailing: context.tr('settings.models.unsaved', 'unsaved'),
          expanded: true,
          onToggle: _closeEditor,
          editor: _ModelEditor(
            key: const ValueKey<String>('new-model-configuration'),
            controller: widget.controller,
            onSaved: _closeEditor,
            onDeleted: _closeEditor,
            onCancel: _closeEditor,
          ),
        ),
      for (final ModelConfiguration configuration
          in widget.controller.modelConfigurations)
        _SettingsExpansionCard(
          title: configuration.alias?.trim().isNotEmpty ?? false
              ? configuration.alias!
              : configuration.model,
          subtitle: '${configuration.provider} · ${configuration.model}',
          trailing: configuration.hasApiKey
              ? context.tr('settings.models.apiKeySaved', 'API key saved')
              : null,
          expanded: _expandedModelId == configuration.id,
          onToggle: () => _toggleModel(configuration.id),
          editor: _expandedModelId == configuration.id
              ? _ModelEditor(
                  key: ValueKey<String>(configuration.id),
                  controller: widget.controller,
                  existing: configuration,
                  onSaved: _closeEditor,
                  onDeleted: _closeEditor,
                  onCancel: _closeEditor,
                )
              : null,
        ),
    ];
  }
}

/// Shown only while the engine's provider list cannot be loaded, so the editor
/// still works. The names resolve to the same providers as the loaded list.
const List<String> _fallbackProviders = <String>[
  'Anthropic',
  'Bedrock',
  'Cerebras',
  'Cohere',
  'Gemini',
  'Groq',
  'Hugging Face',
  'Mistral',
  'OpenAI',
  'OpenRouter',
  'xAI',
  'Azure AI Foundry',
  'DeepSeek',
  'Fireworks AI',
  'GitHub Models',
  'LiteLLM',
  'Ollama',
  'Custom',
  'LM Studio',
  'Perplexity',
  'Together AI',
];

final class _ModelEditor extends StatefulWidget {
  const _ModelEditor({
    required this.controller,
    required this.onSaved,
    required this.onDeleted,
    required this.onCancel,
    this.existing,
    super.key,
  });

  final DashboardSettingsController controller;
  final ModelConfiguration? existing;
  final VoidCallback onSaved;
  final VoidCallback onDeleted;
  final VoidCallback onCancel;

  @override
  State<_ModelEditor> createState() => _ModelEditorState();
}

/// What a model reads. Text is always supported, so it is not a choice.
const List<String> _inputChoices = <String>[
  'vision',
  'audio_input',
  'video_input',
  'file_input',
];

const List<String> _voiceChoices = <String>[
  'chat',
  'speech_to_text',
  'text_to_speech',
  'realtime',
];

/// The label of a capability flag in the model editor.
String _capabilityLabel(BuildContext context, String flag) => switch (flag) {
  'vision' => context.tr('settings.models.cap.vision', 'Accepts images'),
  'audio_input' => context.tr('settings.models.cap.audioInput', 'Accepts audio'),
  'video_input' => context.tr('settings.models.cap.videoInput', 'Accepts video'),
  'file_input' => context.tr(
    'settings.models.cap.fileInput',
    'Accepts documents',
  ),
  'chat' => context.tr('settings.models.cap.chat', 'Chat model'),
  'speech_to_text' => context.tr(
    'settings.models.cap.speechToText',
    'Speech to text (dictation)',
  ),
  'text_to_speech' => context.tr(
    'settings.models.cap.textToSpeech',
    'Text to speech (read aloud)',
  ),
  'realtime' => context.tr('settings.models.cap.realtime', 'Realtime voice'),
  _ => flag,
};

/// Where the Browse button gets its models, if anywhere.
enum _ModelSource { none, catalogue, endpoint }

/// "128000" as "128K" and "1000000" as "1M", for a model's context window.
String _compactTokens(int tokens) {
  if (tokens >= 1000000) {
    final String value = (tokens / 1000000).toStringAsFixed(1);
    return '${value.endsWith('.0') ? value.substring(0, value.length - 2) : value}M';
  }
  if (tokens >= 1000) return '${(tokens / 1000).round()}K';
  return '$tokens';
}

/// The engine's own message for a failed request, else the error as text.
String _modelRequestMessage(BuildContext context, Object error) {
  if (error is EngineApiException) return error.engineMessage ?? '$error';
  if (error is TimeoutException) {
    return context.tr(
      'settings.models.requestTimedOut',
      'The request timed out.',
    );
  }
  return '$error';
}

final class _ModelEditorState extends State<_ModelEditor> {
  late final TextEditingController _alias;
  late final TextEditingController _model;
  late final TextEditingController _apiKey;
  late final TextEditingController _baseUrl;
  late final TextEditingController _contextWindow;
  late String _provider;

  /// The protocol of a custom endpoint. Other providers decide it themselves.
  late ApiType _apiType;

  /// What the user says this model can do. A flag that is absent is left to
  /// the engine to infer (the 'Auto' choice).
  late Map<String, bool> _capabilities;

  /// The model last chosen from a list, to show what it reads.
  CatalogModel? _picked;
  String? _error;
  bool _isSubmitting = false;
  bool _isBrowsing = false;

  @override
  void initState() {
    super.initState();
    final ModelConfiguration? existing = widget.existing;
    _capabilities = <String, bool>{...?existing?.capabilities};
    _alias = TextEditingController(text: existing?.alias);
    _model = TextEditingController(text: existing?.model);
    _apiKey = TextEditingController();
    _baseUrl = TextEditingController(text: existing?.baseUrl);
    _contextWindow = TextEditingController(
      text: existing?.contextWindow?.toString(),
    );
    _provider = existing?.provider ?? 'OpenAI';
    _apiType = existing?.apiType ?? ApiType.openai;
    // The load notifies listeners, which must not happen while the tree is
    // still being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(widget.controller.loadCatalogProviders());
    });
  }

  @override
  void dispose() {
    _alias.dispose();
    _model.dispose();
    _apiKey.dispose();
    _baseUrl.dispose();
    _contextWindow.dispose();
    super.dispose();
  }

  // ---- what the chosen provider means -------------------------------------

  CatalogProviders? get _providers => widget.controller.catalogProviders;

  /// The list entry for the chosen provider. A name the list does not know is
  /// a custom endpoint, as it was before the list existed.
  CatalogProvider? get _entry => _providers?.forName(_provider);

  bool get _isCustom => _entry != null
      ? _entry!.isCustom
      : !_fallbackProviders.contains(_provider) || _provider == 'Custom';

  /// The protocol the engine will use: the user's choice for a custom
  /// endpoint, else the provider's own.
  ApiType? get _effectiveApiType => _isCustom ? _apiType : _entry?.apiType;

  String get _enteredBaseUrl => _baseUrl.text.trim();

  /// The URL the engine would call: the typed one, else the provider's default.
  String? get _resolvedBaseUrl =>
      _enteredBaseUrl.isNotEmpty ? _enteredBaseUrl : _entry?.baseUrl;

  _ModelSource get _source {
    final CatalogProvider? entry = _entry;
    if (entry != null &&
        !entry.isCustom &&
        entry.kind != 'local' &&
        entry.inCatalog &&
        entry.modelCount > 0 &&
        _providers?.catalogAvailable == true) {
      return _ModelSource.catalogue;
    }
    final ApiType? type = _effectiveApiType;
    final bool speaksModelList =
        type == ApiType.openai || type == ApiType.anthropic;
    final bool hasUrl = (_resolvedBaseUrl ?? '').isNotEmpty;
    return speaksModelList && hasUrl
        ? _ModelSource.endpoint
        : _ModelSource.none;
  }

  // ---- browsing models ----------------------------------------------------

  String? _modelSubtitle(CatalogModel model) {
    final bool named =
        (model.displayName ?? '').trim().isNotEmpty &&
        model.displayName != model.id;
    final List<String> parts = <String>[
      if (named) model.id,
      if (model.contextWindow != null)
        context.tr(
          'settings.models.contextSize',
          '{size} context',
          args: <String, Object?>{
            'size': _compactTokens(model.contextWindow!),
          },
        ),
      if (!model.matched)
        context.tr('settings.models.notInCatalogue', 'Not in the catalogue'),
    ];
    return parts.isEmpty ? null : parts.join('  ·  ');
  }

  Future<void> _browse() async {
    final _ModelSource source = _source;
    final CatalogProvider? entry = _entry;
    final ApiType? type = _effectiveApiType;
    if (source == _ModelSource.none) return;
    setState(() {
      _error = null;
      _isBrowsing = true;
    });
    final DashboardSettingsController controller = widget.controller;
    try {
      final CatalogModels models = source == _ModelSource.catalogue
          ? await controller.searchCatalogModels(entry!)
          : await controller.probeModelEndpoint(
              apiType: type!,
              baseUrl: _resolvedBaseUrl,
              apiKey: _apiKey.text,
              modelConfigId: widget.existing?.id,
            );
      if (!mounted) return;
      setState(() => _isBrowsing = false);
      CatalogModel? current;
      for (final CatalogModel model in models.models) {
        if (model.id == _model.text.trim()) current = model;
      }
      final CatalogModel? picked = await showAppOptionPicker<CatalogModel>(
        context: context,
        title: source == _ModelSource.catalogue
            ? context.tr(
                'settings.models.picker.fromProvider',
                'Models from {provider}',
                args: <String, Object?>{'provider': entry!.displayName},
              )
            : context.tr(
                'settings.models.picker.fromEndpoint',
                'Models from your endpoint',
              ),
        searchHint: context.tr(
          'settings.models.picker.search',
          'Search models',
        ),
        emptyMessage: context.tr(
          'settings.models.picker.empty',
          'This provider lists no models.',
        ),
        selected: current,
        options: <AppPickerOption<CatalogModel>>[
          for (final CatalogModel model in models.models)
            AppPickerOption<CatalogModel>(
              value: model,
              title: (model.displayName ?? '').trim().isEmpty
                  ? model.id
                  : model.displayName!,
              subtitle: _modelSubtitle(model),
              icons: inputModePickerIcons(model.inputModes),
              searchText: model.id,
            ),
        ],
      );
      if (picked == null || !mounted) return;
      setState(() {
        _picked = picked;
        _model.text = picked.id;
        if (_contextWindow.text.trim().isEmpty &&
            picked.contextWindow != null) {
          _contextWindow.text = '${picked.contextWindow}';
        }
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _isBrowsing = false;
        _error = _modelRequestMessage(context, error);
      });
    }
  }

  // ---- saving -------------------------------------------------------------

  Future<void> _save() async {
    final String contextText = _contextWindow.text.trim();
    final int? parsedContext = contextText.isEmpty
        ? null
        : int.tryParse(contextText);
    if (_model.text.trim().isEmpty ||
        (contextText.isNotEmpty &&
            (parsedContext == null || parsedContext <= 0))) {
      setState(
        () => _error = context.tr(
          'settings.models.error.required',
          'Model is required and context window must be positive.',
        ),
      );
      return;
    }
    if (_isCustom && _enteredBaseUrl.isEmpty) {
      setState(
        () => _error = context.tr(
          'settings.models.error.customUrl',
          'A custom endpoint needs a base URL.',
        ),
      );
      return;
    }
    if (_enteredBaseUrl.isNotEmpty &&
        !RegExp(
          r'^https?://',
          caseSensitive: false,
        ).hasMatch(_enteredBaseUrl)) {
      setState(
        () => _error = context.tr(
          'settings.models.error.urlScheme',
          'The base URL must start with http:// or https://.',
        ),
      );
      return;
    }
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool saved = await widget.controller.saveModelConfiguration(
      existing: widget.existing,
      request: ModelConfigurationRequest(
        provider: _provider,
        model: _model.text.trim(),
        alias: _nullIfEmpty(_alias.text),
        baseUrl: _nullIfEmpty(_baseUrl.text),
        contextWindow: parsedContext,
        apiKey: _nullIfEmpty(_apiKey.text),
        clearApiKey: false,
        capabilities: Map<String, bool>.unmodifiable(_capabilities),
        apiType: _isCustom ? _apiType : null,
        clearApiType: !_isCustom && widget.existing?.apiType != null,
      ),
    );
    if (!mounted) return;
    if (saved) {
      widget.onSaved();
      return;
    }
    setState(() {
      _error = '${widget.controller.modelsError}';
      _isSubmitting = false;
    });
  }

  Future<void> _delete() async {
    final ModelConfiguration? existing = widget.existing;
    if (existing == null) return;
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool deleted = await widget.controller.deleteModelConfiguration(
      existing,
    );
    if (!mounted) return;
    if (deleted) {
      widget.onDeleted();
      return;
    }
    setState(() {
      _error = '${widget.controller.modelsError}';
      _isSubmitting = false;
    });
  }

  // ---- building -----------------------------------------------------------

  Widget _capabilityDropdown(String flag, String label) => AppDropdown(
    label: label,
    value: switch (_capabilities[flag]) {
      true => 'Yes',
      false => 'No',
      null => 'Auto',
    },
    options: const <String>['Auto', 'Yes', 'No'],
    optionLabels: <String, String>{
      'Auto': context.tr('settings.models.cap.auto', 'Auto'),
      'Yes': context.tr('settings.models.cap.yes', 'Yes'),
      'No': context.tr('settings.models.cap.no', 'No'),
    },
    enabled: !_isSubmitting,
    onChanged: (String value) => setState(() {
      if (value == 'Auto') {
        _capabilities.remove(flag);
      } else {
        _capabilities[flag] = value == 'Yes';
      }
    }),
  );

  Widget _modelField() {
    final _ModelSource source = _source;
    final bool listed = _picked != null && _picked!.id == _model.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppFieldLabel(context.tr('settings.models.model', 'Model')),
        AppFieldRow(
          field: AppTextField(
            controller: _model,
            enabled: !_isSubmitting,
            hintText: source == _ModelSource.none
                ? context.tr('settings.models.modelName', 'Model name')
                : context.tr(
                    'settings.models.modelNameBrowse',
                    'Model name, or browse the list',
                  ),
            onChanged: (String _) => setState(() {}),
          ),
          actions: <Widget>[
            if (source != _ModelSource.none)
              AppIconButton(
                outlined: true,
                busy: _isBrowsing,
                tooltip: source == _ModelSource.catalogue
                    ? context.tr('settings.models.browse', 'Browse models')
                    : context.tr(
                        'settings.models.fetch',
                        'Fetch models from the endpoint',
                      ),
                icon: FluentIcons.list_20_regular,
                onPressed: _isSubmitting || _isBrowsing ? null : _browse,
              ),
          ],
        ),
        if (listed) ...<Widget>[
          const SizedBox(height: AppSpacing.row),
          _pickedSummary(_picked!),
        ],
      ],
    );
  }

  /// What the chosen model reads, so the user can see it without opening the
  /// capability list.
  Widget _pickedSummary(CatalogModel model) {
    final TextStyle? style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    if (!model.matched) {
      return Text(
        context.tr(
          'settings.models.notInCatalogueHelp',
          'Not in the catalogue, so only text is assumed. Set what it accepts '
              'below.',
        ),
        style: style,
      );
    }
    final Color color = Theme.of(context).colorScheme.onSurface;
    return Wrap(
      spacing: AppSpacing.control,
      runSpacing: AppSpacing.control,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text(context.tr('settings.models.reads', 'Reads'), style: style),
        for (final InputMode mode in model.inputModes)
          Tooltip(
            message: mode.label,
            child: Icon(inputModeIcon(mode), size: 18, color: color),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (BuildContext context, Widget? _) {
      final CatalogProviders? providers = _providers;
      final List<String> providerNames = providers == null
          ? _fallbackProviders
          : <String>[
              for (final CatalogProvider provider in providers.providers)
                provider.displayName,
            ];
      final CatalogProvider? entry = _entry;
      final String providerValue =
          entry?.displayName ??
          (_fallbackProviders.contains(_provider) ? _provider : 'Custom');
      final String? defaultUrl = entry?.baseUrl;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppTextField(
            label: context.tr('settings.models.alias', 'Alias'),
            controller: _alias,
            enabled: !_isSubmitting,
            hintText: context.tr(
              'settings.models.aliasHint',
              'Configuration name',
            ),
          ),
          AppDropdown(
            label: context.tr('settings.models.provider', 'Provider'),
            value: providerValue,
            options: providerNames,
            enabled: !_isSubmitting,
            onChanged: (String value) => setState(() {
              _provider = value;
              _picked = null;
            }),
          ),
          if (_isCustom)
            AppDropdown(
              label: context.tr('settings.models.apiType', 'API type'),
              value: _apiType.label,
              options: <String>[
                for (final ApiType type in ApiType.custom) type.label,
              ],
              enabled: !_isSubmitting,
              onChanged: (String value) => setState(() {
                _apiType = ApiType.custom.firstWhere(
                  (ApiType type) => type.label == value,
                );
                _picked = null;
              }),
            ),
          AppTextField(
            label: context.tr('settings.models.baseUrl', 'Base URL'),
            controller: _baseUrl,
            enabled: !_isSubmitting,
            keyboardType: TextInputType.url,
            hintText: _isCustom
                ? context.tr(
                    'settings.models.baseUrlRequired',
                    'https://host/v1 (required)',
                  )
                : defaultUrl != null
                ? context.tr(
                    'settings.models.baseUrlDefault',
                    'Default: {url}',
                    args: <String, Object?>{'url': defaultUrl},
                  )
                : context.tr(
                    'settings.models.baseUrlOptional',
                    'Optional endpoint URL',
                  ),
            onChanged: (String _) => setState(() {}),
          ),
          AppTextField(
            label: context.tr('settings.models.apiKey', 'API Key'),
            controller: _apiKey,
            enabled: !_isSubmitting,
            obscureText: true,
            helperText: widget.existing?.hasApiKey ?? false
                ? context.tr(
                    'settings.models.apiKeyKeep',
                    'Leave blank to keep the saved API key.',
                  )
                : context.tr(
                    'settings.models.apiKeyStored',
                    'Stored encrypted by the engine.',
                  ),
          ),
          _modelField(),
          AppTextField(
            label: context.tr(
              'settings.models.contextWindow',
              'Context Window (tokens)',
            ),
            controller: _contextWindow,
            enabled: !_isSubmitting,
            keyboardType: TextInputType.number,
            hintText: context.tr(
              'settings.models.contextWindowHint',
              'Optional token limit',
            ),
          ),
          AppDisclosure(
            title: context.tr('settings.models.advanced', 'Advanced'),
            subtitle: context.tr(
              'settings.models.advancedHelp',
              'Correct what the model accepts and which voice features it '
                  'offers. Most models work without changing these.',
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AppFieldLabel(context.tr('settings.models.inputs', 'Inputs')),
                Text(
                  context.tr(
                    'settings.models.inputsHelp',
                    'Text is always supported. Auto lets the engine decide from '
                        'what the model catalogue says about the model. Set a value '
                        'only to correct it. The chat composer shows attach, audio '
                        'and video controls for the inputs a model accepts.',
                  ),
                ),
                for (final String flag in _inputChoices)
                  _capabilityDropdown(flag, _capabilityLabel(context, flag)),
                AppFieldLabel(
                  context.tr('settings.models.chatVoice', 'Chat and voice'),
                ),
                Text(
                  context.tr(
                    'settings.models.chatVoiceHelp',
                    'Features such as dictation, read aloud and realtime voice '
                        'appear when a model supports them.',
                  ),
                ),
                for (final String flag in _voiceChoices)
                  _capabilityDropdown(flag, _capabilityLabel(context, flag)),
              ],
            ),
          ),
          if (_error != null) AppFormError(error: _error!),
          const SizedBox(height: 18),
          AppButtonRow(
            children: <Widget>[
              if (widget.existing != null)
                TextButton(
                  onPressed: _isSubmitting ? null : _delete,
                  child: Text(context.tr('settings.models.delete', 'Delete')),
                ),
              TextButton(
                onPressed: _isSubmitting ? null : widget.onCancel,
                child: Text(context.tr('settings.models.cancel', 'Cancel')),
              ),
              FilledButton(
                onPressed: _isSubmitting ? null : _save,
                child: Text(
                  _isSubmitting
                      ? context.tr('settings.models.saving', 'Saving…')
                      : context.tr('settings.models.save', 'Save'),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}

final class _ToolsSettingsPage extends StatefulWidget {
  const _ToolsSettingsPage({required this.controller});

  final DashboardSettingsController controller;

  @override
  State<_ToolsSettingsPage> createState() => _ToolsSettingsPageState();
}

final class _ToolsSettingsPageState extends State<_ToolsSettingsPage> {
  String? _expandedToolUuid;
  bool _isCreating = false;

  void _startCreating() {
    setState(() {
      _isCreating = true;
      _expandedToolUuid = null;
    });
  }

  void _toggleTool(String uuid) {
    setState(() {
      _isCreating = false;
      _expandedToolUuid = _expandedToolUuid == uuid ? null : uuid;
    });
  }

  void _closeEditor() {
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _expandedToolUuid = null;
    });
  }

  Future<void> _reload() async {
    _closeEditor();
    await widget.controller.loadTools();
  }

  @override
  Widget build(BuildContext context) {
    final bool expandedToolExists = widget.controller.tools.any(
      (ToolRegistryEntry tool) => tool.uuid == _expandedToolUuid,
    );
    final bool hasOpenEditor = _isCreating || expandedToolExists;
    return _SettingsBody(
      title: context.tr('settings.tools.title', 'Tools'),
      children: <Widget>[
        _SettingsToolbar(
          reload: _reload,
          addLabel: context.tr('settings.tools.new', 'New tool'),
          add: _startCreating,
        ),
        Text(
          context.tr(
            'settings.tools.intro',
            'Register MCP servers, command line tools and external ACP agents the assistant can use. Credentials are stored encrypted and are never returned to this app.',
          ),
        ),
        if (widget.controller.isLoadingTools) const LinearProgressIndicator(),
        if (!hasOpenEditor && widget.controller.toolsError != null)
          AppFormError(error: widget.controller.toolsError!),
        if (!widget.controller.isLoadingTools &&
            widget.controller.tools.isEmpty &&
            !_isCreating)
          AppEmptyMessage(
            context.tr(
              'settings.tools.empty',
              'No configured tools yet. Add one to make it available in policies.',
            ),
          ),
        if (_isCreating)
          _SettingsExpansionCard(
            title: context.tr('settings.tools.new', 'New tool'),
            subtitle: context.tr(
              'settings.tools.newSubtitle',
              'Register an MCP server, command line tool or ACP agent',
            ),
            trailing: context.tr('settings.tools.unsaved', 'unsaved'),
            expanded: true,
            onToggle: _closeEditor,
            editor: _ToolEditor(
              key: const ValueKey<String>('new-tool'),
              controller: widget.controller,
              onSaved: _closeEditor,
              onDeleted: _closeEditor,
              onCancel: _closeEditor,
            ),
          ),
        for (final ToolRegistryEntry tool in widget.controller.tools)
          _SettingsExpansionCard(
            title: tool.alias?.trim().isNotEmpty ?? false
                ? tool.alias!
                : tool.name,
            subtitle: <String>[
              _toolTypeText(context, tool.toolType),
              if (_toolLocation(tool) != null) _toolLocation(tool)!,
            ].join(' · '),
            trailing: tool.authType == 'oauth'
                ? (tool.oauthConnected ?? false)
                      ? context.tr('settings.tools.connected', 'Connected')
                      : context.tr(
                          'settings.tools.notConnected',
                          'Not connected',
                        )
                : tool.hasAuthConfig
                ? context.tr(
                    'settings.tools.credentialsSaved',
                    'Credentials saved',
                  )
                : tool.status,
            expanded: _expandedToolUuid == tool.uuid,
            onToggle: () => _toggleTool(tool.uuid),
            editor: _expandedToolUuid == tool.uuid
                ? _ToolEditor(
                    key: ValueKey<String>(tool.uuid),
                    controller: widget.controller,
                    existing: tool,
                    onSaved: _closeEditor,
                    onDeleted: _closeEditor,
                    onCancel: _closeEditor,
                  )
                : null,
          ),
      ],
    );
  }
}

/// The settings pages' expansion panel: the kit's [AppExpansionCard] with the
/// editor as its body.
final class _SettingsExpansionCard extends StatelessWidget {
  const _SettingsExpansionCard({
    required this.title,
    required this.subtitle,
    required this.expanded,
    required this.onToggle,
    this.trailing,
    this.editor,
  });

  final String title;
  final String subtitle;
  final String? trailing;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? editor;

  @override
  Widget build(BuildContext context) => AppExpansionCard(
    title: title,
    subtitle: subtitle,
    trailingLabel: trailing,
    expanded: expanded,
    onToggle: onToggle,
    child: editor,
  );
}

const String _mcpToolLabel = 'MCP server';
const String _cliToolLabel = 'Command line tool';
const String _acpToolLabel = 'ACP agent';
const String _acpReadOnlyLabel = 'Read only';
const String _acpAllowAllLabel = 'Allow all actions';
const String _stdioConnectionLabel = 'Command (stdio)';
const String _httpConnectionLabel = 'HTTP URL';

String _toolTypeLabel(String toolType) => switch (toolType) {
  'mcp' => _mcpToolLabel,
  'cli' => _cliToolLabel,
  'acp' => _acpToolLabel,
  'script' => 'Script (legacy)',
  'api' => 'API (legacy)',
  _ => toolType,
};

/// The tool type as shown on screen; [_toolTypeLabel] is the stored English
/// value the type dropdown compares.
String _toolTypeText(BuildContext context, String toolType) =>
    switch (toolType) {
      'mcp' => context.tr('settings.tools.type.mcp', 'MCP server'),
      'cli' => context.tr('settings.tools.type.cli', 'Command line tool'),
      'acp' => context.tr('settings.tools.type.acp', 'ACP agent'),
      'script' => context.tr('settings.tools.type.script', 'Script (legacy)'),
      'api' => context.tr('settings.tools.type.api', 'API (legacy)'),
      _ => toolType,
    };

String? _toolLocation(ToolRegistryEntry tool) {
  final String? value = switch (tool.toolType) {
    'script' => tool.scriptPath,
    'cli' || 'acp' => tool.command,
    'mcp' =>
      (tool.command?.trim().isNotEmpty ?? false)
          ? tool.command
          : tool.endpointUrl,
    _ => tool.endpointUrl,
  };
  return value == null || value.trim().isEmpty ? null : value;
}

final class _ToolEditor extends StatefulWidget {
  const _ToolEditor({
    required this.controller,
    required this.onSaved,
    required this.onDeleted,
    required this.onCancel,
    this.existing,
    super.key,
  });

  final DashboardSettingsController controller;
  final ToolRegistryEntry? existing;
  final VoidCallback onSaved;
  final VoidCallback onDeleted;
  final VoidCallback onCancel;

  @override
  State<_ToolEditor> createState() => _ToolEditorState();
}

final class _ToolEditorState extends State<_ToolEditor> {
  static const List<String> _scriptLanguages = <String>[
    'python',
    'javascript',
    'typescript',
  ];
  static const List<String> _authenticationTypes = <String>['None', 'API key'];
  static const List<String> _mcpAuthenticationTypes = <String>[
    'None',
    'API key',
    'OAuth',
  ];
  static const List<String> _connectionLabels = <String>[
    _stdioConnectionLabel,
    _httpConnectionLabel,
  ];

  late final TextEditingController _alias;
  late final TextEditingController _description;
  late final TextEditingController _scriptPath;
  late final TextEditingController _endpointUrl;
  late final TextEditingController _authConfig;
  late final TextEditingController _oauthClientId;
  late final TextEditingController _oauthClientSecret;
  late final TextEditingController _oauthScopes;
  final TextEditingController _oauthPaste = TextEditingController();
  late final TextEditingController _command;
  late final TextEditingController _args;
  late final TextEditingController _cwd;
  late final TextEditingController _env;
  late String _toolType;
  late bool _isHttp;
  late String _scriptLanguage;
  late String _authType;
  late String _acpPermissions;
  String? _error;
  bool _isSubmitting = false;

  /// The sign-in started by Connect that is waiting for the pasted address.
  String? _pendingAuthId;
  bool _isConnecting = false;

  /// Legacy rows keep their own type in the dropdown so nothing is lost.
  List<String> get _toolTypes => <String>[
    'mcp',
    'cli',
    'acp',
    if (widget.existing?.toolType == 'script' ||
        widget.existing?.toolType == 'api')
      widget.existing!.toolType,
  ];

  @override
  void initState() {
    super.initState();
    final ToolRegistryEntry? existing = widget.existing;
    _alias = TextEditingController(text: existing?.alias ?? existing?.name);
    _description = TextEditingController(text: existing?.description);
    _scriptPath = TextEditingController(text: existing?.scriptPath);
    _endpointUrl = TextEditingController(text: existing?.endpointUrl);
    _authConfig = TextEditingController();
    _oauthClientId = TextEditingController(text: existing?.oauthClientId);
    // Write-only: the saved secret is never shown or prefilled.
    _oauthClientSecret = TextEditingController();
    _oauthScopes = TextEditingController(text: existing?.oauthScopes);
    _oauthPaste.addListener(_onPasteChanged);
    _command = TextEditingController(text: existing?.command);
    _args = TextEditingController(text: existing?.args.join('\n'));
    _cwd = TextEditingController(text: existing?.cwd);
    _env = TextEditingController(
      text: existing?.env.entries
          .map(
            (MapEntry<String, String> entry) => '${entry.key}=${entry.value}',
          )
          .join('\n'),
    );
    _toolType =
        <String>[
          'mcp',
          'cli',
          'acp',
          'script',
          'api',
        ].contains(existing?.toolType)
        ? existing!.toolType
        : 'mcp';
    _acpPermissions = existing?.permissions == 'allow_all'
        ? 'allow_all'
        : 'read_only';
    _isHttp =
        existing != null &&
        (existing.transport == 'http' ||
            ((existing.endpointUrl?.trim().isNotEmpty ?? false) &&
                !(existing.command?.trim().isNotEmpty ?? false)));
    _scriptLanguage = _scriptLanguages.contains(existing?.scriptLanguage)
        ? existing!.scriptLanguage!
        : 'python';
    _authType = existing?.authType?.toLowerCase() == 'oauth'
        ? 'oauth'
        : existing?.authType?.toLowerCase() == 'api_key' ||
              (existing?.hasAuthConfig ?? false)
        ? 'api_key'
        : 'None';
  }

  void _onPasteChanged() => setState(() {});

  @override
  void dispose() {
    _alias.dispose();
    _description.dispose();
    _scriptPath.dispose();
    _endpointUrl.dispose();
    _authConfig.dispose();
    _oauthClientId.dispose();
    _oauthClientSecret.dispose();
    _oauthScopes.dispose();
    _oauthPaste.removeListener(_onPasteChanged);
    _oauthPaste.dispose();
    _command.dispose();
    _args.dispose();
    _cwd.dispose();
    _env.dispose();
    super.dispose();
  }

  bool get _isScript => _toolType == 'script';
  bool get _isCli => _toolType == 'cli';
  bool get _isAcp => _toolType == 'acp';
  bool get _isStdio => _toolType == 'mcp' && !_isHttp;
  bool get _isEndpoint => _toolType == 'api' || (_toolType == 'mcp' && _isHttp);
  bool get _hasCommand => _isCli || _isStdio || _isAcp;

  /// Environment variables apply to stdio MCP servers and ACP agents.
  bool get _hasEnv => _isStdio || _isAcp;

  /// OAuth only exists for MCP servers reached over HTTP.
  bool get _isOAuth => _toolType == 'mcp' && _isHttp && _authType == 'oauth';

  String get _authenticationLabel => switch (_authType) {
    'api_key' => 'API key',
    'oauth' => 'OAuth',
    _ => 'None',
  };

  List<String> _parseArgs() => <String>[
    for (final String line in _args.text.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];

  /// Null when a line is not `KEY=value`.
  Map<String, String>? _parseEnv() {
    final Map<String, String> env = <String, String>{};
    for (final String raw in _env.text.split('\n')) {
      final String line = raw.trim();
      if (line.isEmpty) continue;
      final int separator = line.indexOf('=');
      if (separator <= 0) return null;
      env[line.substring(0, separator).trim()] = line.substring(separator + 1);
    }
    return env;
  }

  String? _validate() {
    if (_alias.text.trim().isEmpty) {
      return _isScript || _toolType == 'api'
          ? context.tr(
              'settings.tools.error.aliasLocation',
              'Alias and the selected tool location are required.',
            )
          : context.tr(
              'settings.tools.error.alias',
              'Alias is required.',
            );
    }
    if (_isScript && _scriptPath.text.trim().isEmpty) {
      return context.tr(
        'settings.tools.error.aliasLocation',
        'Alias and the selected tool location are required.',
      );
    }
    if (_isEndpoint) {
      final String url = _endpointUrl.text.trim();
      if (url.isEmpty) {
        return _toolType == 'api'
            ? context.tr(
                'settings.tools.error.aliasLocation',
                'Alias and the selected tool location are required.',
              )
            : context.tr(
                'settings.tools.error.endpoint',
                'Endpoint URL is required.',
              );
      }
      if (_toolType == 'mcp') {
        final Uri? uri = Uri.tryParse(url);
        if (uri == null ||
            !(uri.scheme == 'http' || uri.scheme == 'https') ||
            uri.host.isEmpty) {
          return _isOAuth
              ? context.tr(
                  'settings.tools.error.oauthEndpoint',
                  'OAuth needs an endpoint URL starting with http:// or https://.',
                )
              : context.tr(
                  'settings.tools.error.endpointScheme',
                  'Endpoint URL must start with http:// or https://.',
                );
        }
      }
    }
    if (_hasCommand && _command.text.trim().isEmpty) {
      return context.tr(
        'settings.tools.error.command',
        'Command is required.',
      );
    }
    if (_isCli && _description.text.trim().isEmpty) {
      return context.tr(
        'settings.tools.error.cliDescription',
        'Description is required for command line tools.',
      );
    }
    if (_hasEnv && _parseEnv() == null) {
      return context.tr(
        'settings.tools.error.env',
        'Environment lines must look like KEY=value.',
      );
    }
    return null;
  }

  Future<void> _save() async {
    final String? problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final ToolRegistryEntry? existing = widget.existing;
    final bool hadCommand = existing?.command?.trim().isNotEmpty ?? false;
    final bool hadEndpoint = existing?.endpointUrl?.trim().isNotEmpty ?? false;
    final bool hadClientId =
        existing?.oauthClientId?.trim().isNotEmpty ?? false;
    final bool saved = await widget.controller.saveTool(
      existing: existing,
      request: ToolRegistryRequest(
        alias: _alias.text.trim(),
        description: _nullIfEmpty(_description.text),
        toolType: _toolType,
        scriptPath: _isScript ? _scriptPath.text.trim() : null,
        scriptLanguage: _isScript ? _scriptLanguage : null,
        endpointUrl: _isEndpoint ? _endpointUrl.text.trim() : null,
        clearEndpointUrl: !_isEndpoint && hadEndpoint,
        authType: _isOAuth
            ? 'oauth'
            : _isEndpoint && _authType == 'api_key'
            ? 'api_key'
            : null,
        authConfigJson: _isEndpoint && _authType == 'api_key'
            ? _nullIfEmpty(_authConfig.text)
            : null,
        clearAuthConfig: !_isEndpoint || _authType != 'api_key',
        oauthClientId: _isOAuth
            ? _oauthValue(_oauthClientId, hadClientId)
            : null,
        oauthClientSecret: _isOAuth
            ? _nullIfEmpty(_oauthClientSecret.text)
            : null,
        // Dropping a custom client id back to automatic registration also
        // drops the secret that belonged to it.
        clearOauthClientSecret:
            _isOAuth &&
            hadClientId &&
            _oauthClientId.text.trim().isEmpty &&
            _oauthClientSecret.text.trim().isEmpty,
        oauthScopes: _isOAuth
            ? _oauthValue(
                _oauthScopes,
                existing?.oauthScopes?.trim().isNotEmpty ?? false,
              )
            : null,
        command: _hasCommand ? _command.text.trim() : null,
        args: _hasCommand ? _parseArgs() : null,
        env: _hasEnv ? _parseEnv() : null,
        cwd: _hasCommand ? _nullIfEmpty(_cwd.text) : null,
        clearCommand: !_hasCommand && hadCommand,
        permissions: _isAcp ? _acpPermissions : null,
        status: existing?.status,
      ),
    );
    if (!mounted) return;
    if (saved) {
      widget.onSaved();
      return;
    }
    setState(() {
      _error = '${widget.controller.toolsError}';
      _isSubmitting = false;
    });
  }

  Future<void> _delete() async {
    final ToolRegistryEntry? existing = widget.existing;
    if (existing == null) return;
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool deleted = await widget.controller.deleteTool(existing);
    if (!mounted) return;
    if (deleted) {
      widget.onDeleted();
      return;
    }
    setState(() {
      _error = '${widget.controller.toolsError}';
      _isSubmitting = false;
    });
  }

  /// The trimmed text, or null to leave the saved value alone. An empty string
  /// is sent only to clear a value that was saved before.
  String? _oauthValue(TextEditingController field, bool hadValue) {
    final String? value = _nullIfEmpty(field.text);
    return value ?? (hadValue ? '' : null);
  }

  String _describeToolError(Object error) =>
      error is EngineApiException ? error.engineMessage ?? '$error' : '$error';

  /// Starts the browser sign-in; the address the browser ends on can be pasted
  /// back below when this device cannot be reached by the redirect.
  Future<void> _connect() async {
    final ToolRegistryEntry? existing = widget.existing;
    if (existing == null) return;
    setState(() {
      _error = null;
      _isConnecting = true;
    });
    final ToolAuthorizeResult? result = await widget.controller.authorizeTool(
      existing,
    );
    if (!mounted) return;
    if (result == null) {
      setState(() {
        _error = _describeToolError(widget.controller.toolsError!);
        _isConnecting = false;
      });
      return;
    }
    final String? url = result.url;
    final String? authId = result.authId;
    String? problem;
    if (!result.isConnected && url != null && authId != null) {
      _oauthPaste.clear();
      final Uri? uri = Uri.tryParse(url);
      if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
        problem = context.tr(
          'settings.tools.oauth.notWebLink',
          'The sign-in address is not a web link.',
        );
      } else {
        try {
          if (!await widget.controller.urlLauncher(uri)) {
            if (!mounted) return;
            problem = context.tr(
              'settings.tools.oauth.openYourself',
              'Could not open the browser. Open this address yourself: {url}',
              args: <String, Object?>{'url': url},
            );
          }
        } on Object catch (error) {
          debugPrint('Opening the OAuth sign-in page failed: $error');
          if (!mounted) return;
          problem = context.tr(
            'settings.tools.oauth.openFailed',
            'Could not open the browser: {error}',
            args: <String, Object?>{'error': error},
          );
        }
      }
    } else if (!result.isConnected) {
      problem = context.tr(
        'settings.tools.oauth.noAddress',
        'The engine did not return a sign-in address.',
      );
    }
    if (!mounted) return;
    setState(() {
      _pendingAuthId = result.isConnected ? null : authId;
      _error = problem;
      _isConnecting = false;
    });
  }

  Future<void> _submitPaste() async {
    final String? authId = _pendingAuthId;
    final OAuthPaste? parsed = parseOAuthPaste(_oauthPaste.text);
    if (authId == null || parsed == null) return;
    setState(() {
      _error = null;
      _isConnecting = true;
    });
    final bool done = await widget.controller.completeOAuth(
      authId,
      redirectUrl: parsed.redirectUrl,
      code: parsed.code,
      state: parsed.state,
    );
    if (!mounted) return;
    setState(() {
      _isConnecting = false;
      if (done) {
        _pendingAuthId = null;
        _oauthPaste.clear();
      } else {
        _error = _describeToolError(widget.controller.toolsError!);
      }
    });
  }

  Future<void> _disconnect() async {
    final ToolRegistryEntry? existing = widget.existing;
    if (existing == null) return;
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext context) => AppDialog(
        title: context.tr('settings.tools.oauth.disconnect', 'Disconnect'),
        content: Text(
          context.tr(
            'settings.tools.oauth.disconnectConfirm',
            'Forget the saved sign-in for {name}? You will need to sign in '
                'again to use it.',
            args: <String, Object?>{'name': _toolTitle(existing)},
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr('settings.tools.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(
              context.tr('settings.tools.oauth.disconnect', 'Disconnect'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _error = null;
      _isConnecting = true;
    });
    final bool done = await widget.controller.disconnectTool(existing);
    if (!mounted) return;
    setState(() {
      _isConnecting = false;
      if (done) {
        _pendingAuthId = null;
      } else {
        _error = _describeToolError(widget.controller.toolsError!);
      }
    });
  }

  String _toolTitle(ToolRegistryEntry tool) =>
      tool.alias?.trim().isNotEmpty ?? false ? tool.alias! : tool.name;

  List<Widget> _oauthFields(ToolRegistryEntry? existing) {
    // Connecting needs a saved tool whose registry row already says OAuth.
    final bool canConnect = existing != null && existing.authType == 'oauth';
    final bool connected = existing?.oauthConnected ?? false;
    final bool showPaste = _pendingAuthId != null && !connected;
    final bool busy = _isSubmitting || _isConnecting;
    return <Widget>[
      AppTextField(
        label: context.tr(
          'settings.tools.oauth.clientId',
          'Client ID (optional)',
        ),
        controller: _oauthClientId,
        enabled: !_isSubmitting,
        hintText: context.tr(
          'settings.tools.oauth.clientIdHint',
          'Leave blank to register automatically',
        ),
      ),
      AppTextField(
        label: context.tr(
          'settings.tools.oauth.clientSecret',
          'Client secret (optional)',
        ),
        controller: _oauthClientSecret,
        enabled: !_isSubmitting,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        helperText: context.tr(
          'settings.tools.oauth.clientSecretHelp',
          'Stored encrypted. Leave blank to keep the saved secret.',
        ),
      ),
      AppTextField(
        label: context.tr('settings.tools.oauth.scopes', 'Scopes (optional)'),
        controller: _oauthScopes,
        enabled: !_isSubmitting,
        hintText: context.tr(
          'settings.tools.oauth.scopesHint',
          'Space separated',
        ),
      ),
      if (canConnect) ...<Widget>[
        AppFieldLabel(context.tr('settings.tools.oauth.signIn', 'Sign-in')),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                connected
                    ? context.tr('settings.tools.connected', 'Connected')
                    : context.tr(
                        'settings.tools.notConnected',
                        'Not connected',
                      ),
                key: const ValueKey<String>('oauth-status'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Wrap(
              spacing: 8,
              children: <Widget>[
                if (connected)
                  TextButton(
                    onPressed: busy ? null : _disconnect,
                    child: Text(
                      context.tr('settings.tools.oauth.disconnect', 'Disconnect'),
                    ),
                  ),
                FilledButton(
                  onPressed: busy ? null : _connect,
                  child: Text(
                    _isConnecting
                        ? context.tr(
                            'settings.tools.oauth.connecting',
                            'Connecting…',
                          )
                        : context.tr('settings.tools.oauth.connect', 'Connect'),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (showPaste) ...<Widget>[
          AppFieldLabel(
            context.tr(
              'settings.tools.oauth.pasteLabel',
              'Paste the address or code',
            ),
          ),
          Text(
            context.tr(
              'settings.tools.oauth.pasteHelp',
              'Finish signing in in your browser. If you land on a page that '
                  'cannot be reached, copy its address and paste it here.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          AppTextField(
            controller: _oauthPaste,
            enabled: !busy,
            onSubmitted: (_) => unawaited(_submitPaste()),
            hintText: context.tr(
              'settings.tools.oauth.pasteLabel',
              'Paste the address or code',
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: busy || _oauthPaste.text.trim().isEmpty
                  ? null
                  : _submitPaste,
              child: Text(context.tr('settings.tools.oauth.submit', 'Submit')),
            ),
          ),
        ],
      ],
    ];
  }

  Future<void> _test() async {
    final ToolRegistryEntry? existing = widget.existing;
    if (existing == null) return;
    setState(() => _error = null);
    final ToolTestResult? result = await widget.controller.testTool(existing);
    if (!mounted) return;
    if (result == null) {
      setState(() => _error = '${widget.controller.toolsError}');
    }
  }

  List<Widget> _commandFields({required bool withEnvironment}) => <Widget>[
    AppTextField(
      label: context.tr('settings.tools.command', 'Command'),
      controller: _command,
      enabled: !_isSubmitting,
      hintText: context.tr(
        'settings.tools.commandHint',
        'Executable, e.g. npx',
      ),
    ),
    AppTextField(
      label: context.tr(
        'settings.tools.arguments',
        'Arguments (one per line)',
      ),
      controller: _args,
      enabled: !_isSubmitting,
      minLines: 2,
      maxLines: 6,
      hintText: context.tr(
        'settings.tools.argumentsHint',
        'One argument per line',
      ),
    ),
    AppTextField(
      label: context.tr(
        'settings.tools.cwd',
        'Working directory (optional)',
      ),
      controller: _cwd,
      enabled: !_isSubmitting,
      hintText: context.tr('settings.tools.cwdHint', 'Defaults to the engine'),
    ),
    if (withEnvironment) ...<Widget>[
      AppTextField(
        label: context.tr('settings.tools.env', 'Environment (optional)'),
        controller: _env,
        enabled: !_isSubmitting,
        minLines: 2,
        maxLines: 6,
        hintText: context.tr(
          'settings.tools.envHint',
          'KEY=value, one per line',
        ),
        helperText: context.tr(
          'settings.tools.envHelp',
          'Not encrypted - do not put secrets here.',
        ),
      ),
    ],
  ];

  Widget _testResult(ToolTestResult result) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    if (result.needsAuth) {
      return AppFormError(
        error: context.tr('settings.tools.test.signInRequired', 'Sign-in required'),
      );
    }
    if (!result.ok) {
      return AppFormError(
        error:
            result.error ??
            context.tr(
              'settings.tools.test.failed',
              'The connection test failed.',
            ),
      );
    }
    final int count = result.tools.length;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            count == 1
                ? context.tr(
                    'settings.tools.test.connectedOne',
                    'Connected - {count} tool',
                    args: <String, Object?>{'count': count},
                  )
                : context.tr(
                    'settings.tools.test.connectedOther',
                    'Connected - {count} tools',
                    args: <String, Object?>{'count': count},
                  ),
            style: textTheme.labelMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          for (final ToolTestTool tool in result.tools)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Tooltip(
                      message: tool.description,
                      child: Text(
                        tool.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(tool.operation, style: textTheme.labelSmall),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ToolRegistryEntry? existing = widget.existing;
    final bool isTesting =
        existing != null &&
        widget.controller.testingToolUuids.contains(existing.uuid);
    final bool busy = _isSubmitting || isTesting;
    final ToolTestResult? testResult = existing == null
        ? null
        : widget.controller.toolTestResults[existing.uuid];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppTextField(
          label: context.tr('settings.tools.alias', 'Alias'),
          controller: _alias,
          enabled: !_isSubmitting,
          hintText: context.tr('settings.tools.aliasHint', 'Tool name'),
        ),
        AppDropdown(
          label: context.tr('settings.tools.toolType', 'Tool Type'),
          value: _toolTypeLabel(_toolType),
          options: <String>[
            for (final String type in _toolTypes) _toolTypeLabel(type),
          ],
          optionLabels: <String, String>{
            for (final String type in _toolTypes)
              _toolTypeLabel(type): _toolTypeText(context, type),
          },
          enabled: !_isSubmitting,
          onChanged: (String value) => setState(
            () => _toolType = _toolTypes.firstWhere(
              (String type) => _toolTypeLabel(type) == value,
              orElse: () => _toolType,
            ),
          ),
        ),
        if (_toolType == 'mcp')
          AppDropdown(
            label: context.tr('settings.tools.connection', 'Connection'),
            value: _isHttp ? _httpConnectionLabel : _stdioConnectionLabel,
            options: _connectionLabels,
            optionLabels: <String, String>{
              _stdioConnectionLabel: context.tr(
                'settings.tools.connection.stdio',
                'Command (stdio)',
              ),
              _httpConnectionLabel: context.tr(
                'settings.tools.connection.http',
                'HTTP URL',
              ),
            },
            enabled: !_isSubmitting,
            onChanged: (String value) =>
                setState(() => _isHttp = value == _httpConnectionLabel),
          ),
        if (_hasCommand) ..._commandFields(withEnvironment: _hasEnv),
        if (_isAcp)
          AppDropdown(
            label: context.tr(
              'settings.tools.agentPermissions',
              'Agent permissions',
            ),
            value: _acpPermissions == 'allow_all'
                ? _acpAllowAllLabel
                : _acpReadOnlyLabel,
            options: const <String>[_acpReadOnlyLabel, _acpAllowAllLabel],
            optionLabels: <String, String>{
              _acpReadOnlyLabel: context.tr(
                'settings.tools.permissions.readOnly',
                'Read only',
              ),
              _acpAllowAllLabel: context.tr(
                'settings.tools.permissions.allowAll',
                'Allow all actions',
              ),
            },
            enabled: !_isSubmitting,
            onChanged: (String value) => setState(
              () => _acpPermissions = value == _acpAllowAllLabel
                  ? 'allow_all'
                  : 'read_only',
            ),
          ),
        if (_isScript) ...<Widget>[
          AppDropdown(
            label: context.tr('settings.tools.language', 'Language'),
            value: _scriptLanguage,
            options: _scriptLanguages,
            enabled: !_isSubmitting,
            onChanged: (String value) =>
                setState(() => _scriptLanguage = value),
          ),
          AppTextField(
            label: context.tr('settings.tools.scriptPath', 'Script Path'),
            controller: _scriptPath,
            enabled: !_isSubmitting,
            hintText: context.tr(
              'settings.tools.scriptPathHint',
              'Path to the script',
            ),
          ),
        ],
        if (_isEndpoint) ...<Widget>[
          AppTextField(
            label: context.tr('settings.tools.endpointUrl', 'Endpoint URL'),
            controller: _endpointUrl,
            enabled: !_isSubmitting,
            hintText: 'https://',
          ),
          AppDropdown(
            label: context.tr('settings.tools.authentication', 'Authentication'),
            value: _toolType == 'mcp' || _authType != 'oauth'
                ? _authenticationLabel
                : 'None',
            options: _toolType == 'mcp'
                ? _mcpAuthenticationTypes
                : _authenticationTypes,
            optionLabels: <String, String>{
              'None': context.tr('settings.tools.auth.none', 'None'),
              'API key': context.tr('settings.tools.auth.apiKey', 'API key'),
              'OAuth': 'OAuth',
            },
            enabled: !_isSubmitting,
            onChanged: (String value) => setState(
              () => _authType = switch (value) {
                'API key' => 'api_key',
                'OAuth' => 'oauth',
                _ => 'None',
              },
            ),
          ),
          if (_isOAuth) ..._oauthFields(existing),
          if (_authType == 'api_key') ...<Widget>[
            AppTextField(
              label: context.tr(
                'settings.tools.apiKeyHeader',
                'API key header (JSON)',
              ),
              controller: _authConfig,
              enabled: !_isSubmitting,
              minLines: 2,
              maxLines: 4,
              hintText: '{"x-api-key":"your-api-key"}',
              helperText: existing?.hasAuthConfig ?? false
                  ? context.tr(
                      'settings.tools.credentialsKeep',
                      'Leave blank to keep the saved credentials.',
                    )
                  : context.tr(
                      'settings.tools.credentialsStored',
                      'Stored encrypted by the engine.',
                    ),
            ),
          ],
        ],
        AppTextField(
          label: context.tr('settings.tools.description', 'Description'),
          controller: _description,
          enabled: !_isSubmitting,
          minLines: 2,
          maxLines: 4,
          hintText: _isCli
              ? context.tr(
                  'settings.tools.descriptionCli',
                  'Tell the model what this tool does and how to call it',
                )
              : _isAcp
              ? context.tr(
                  'settings.tools.descriptionAcp',
                  'Tell the model what this agent is good at',
                )
              : context.tr(
                  'settings.tools.descriptionOptional',
                  'Optional description',
                ),
        ),
        if (_error != null) AppFormError(error: _error!),
        const SizedBox(height: 18),
        AppButtonRow(
          children: <Widget>[
            if (existing != null)
              OutlinedButton(
                onPressed: busy ? null : _test,
                child: Text(
                  isTesting
                      ? context.tr('settings.tools.testing', 'Testing…')
                      : context.tr('settings.tools.test', 'Test'),
                ),
              ),
            if (existing != null)
              TextButton(
                onPressed: busy ? null : _delete,
                child: Text(context.tr('settings.tools.delete', 'Delete')),
              ),
            TextButton(
              onPressed: busy ? null : widget.onCancel,
              child: Text(context.tr('settings.tools.cancel', 'Cancel')),
            ),
            FilledButton(
              onPressed: busy ? null : _save,
              child: Text(
                _isSubmitting
                    ? context.tr('settings.tools.saving', 'Saving…')
                    : context.tr('settings.tools.save', 'Save'),
              ),
            ),
          ],
        ),
        if (testResult != null) _testResult(testResult),
      ],
    );
  }
}

/// The Plugins settings page: install plugins from a folder, a zip file or a
/// zip URL, enable/disable them, and remove them. Plugins are installed once
/// and usable in any workspace.
final class _PluginsSettingsPage extends StatefulWidget {
  const _PluginsSettingsPage({required this.controller});

  final DashboardSettingsController controller;

  @override
  State<_PluginsSettingsPage> createState() => _PluginsSettingsPageState();
}

final class _PluginsSettingsPageState extends State<_PluginsSettingsPage> {
  String? _expandedPluginUuid;
  bool _isCreating = false;

  void _startCreating() {
    setState(() {
      _isCreating = true;
      _expandedPluginUuid = null;
    });
  }

  void _togglePlugin(String uuid) {
    setState(() {
      _isCreating = false;
      _expandedPluginUuid = _expandedPluginUuid == uuid ? null : uuid;
    });
  }

  void _closeEditor() {
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _expandedPluginUuid = null;
    });
  }

  Future<void> _reload() async {
    _closeEditor();
    await widget.controller.loadPlugins();
  }

  static String _subtitle(BuildContext context, PluginEntry plugin) => <String>[
    switch (plugin.sourceType) {
      'folder' => context.tr('settings.plugins.source.folder', 'Folder'),
      'zip' => context.tr('settings.plugins.source.zip', 'Zip'),
      'url' => context.tr('settings.plugins.source.url', 'URL'),
      _ => plugin.sourceType,
    },
    if ((plugin.version ?? '').trim().isNotEmpty) 'v${plugin.version!.trim()}',
    if ((plugin.description ?? '').trim().isNotEmpty) plugin.description!.trim(),
  ].join(' · ');

  static String? _trailing(BuildContext context, PluginEntry plugin) =>
      switch ((plugin.enabled, plugin.valid)) {
        (true, true) => null,
        (false, true) => context.tr('settings.plugins.disabled', 'disabled'),
        (true, false) =>
          (plugin.error?.trim().isNotEmpty ?? false)
              ? plugin.error!.trim()
              : context.tr('settings.plugins.invalid', 'invalid'),
        (false, false) => context.tr(
          'settings.plugins.disabledInvalid',
          'disabled · invalid',
        ),
      };

  @override
  Widget build(BuildContext context) {
    final bool expandedExists = widget.controller.plugins.any(
      (PluginEntry plugin) => plugin.uuid == _expandedPluginUuid,
    );
    final bool hasOpenEditor = _isCreating || expandedExists;
    return _SettingsBody(
      title: context.tr('settings.plugins.title', 'Plugins'),
      children: <Widget>[
        _SettingsToolbar(
          reload: _reload,
          addLabel: context.tr('settings.plugins.install', 'Install plugin'),
          add: _startCreating,
        ),
        Text(
          context.tr(
            'settings.plugins.intro',
            'Plugins add web-based panels and tools, rendered in a sandboxed web view. Install one from a folder, a zip file, or a link to a zip. A plugin is installed once and can be used in any workspace.',
          ),
        ),
        if (widget.controller.isLoadingPlugins) const LinearProgressIndicator(),
        if (!hasOpenEditor && widget.controller.pluginsError != null)
          AppFormError(error: widget.controller.pluginsError!),
        if (!widget.controller.isLoadingPlugins &&
            widget.controller.plugins.isEmpty &&
            !_isCreating)
          AppEmptyMessage(
            context.tr(
              'settings.plugins.empty',
              'No plugins yet. Install one from a folder, a zip, or a link.',
            ),
          ),
        if (_isCreating)
          _SettingsExpansionCard(
            title: context.tr('settings.plugins.install', 'Install plugin'),
            subtitle: context.tr(
              'settings.plugins.installSubtitle',
              'Add a plugin from a folder, zip or link',
            ),
            trailing: context.tr('settings.plugins.unsaved', 'unsaved'),
            expanded: true,
            onToggle: _closeEditor,
            editor: _PluginEditor(
              key: const ValueKey<String>('new-plugin'),
              controller: widget.controller,
              onSaved: _closeEditor,
              onDeleted: _closeEditor,
              onCancel: _closeEditor,
            ),
          ),
        for (final PluginEntry plugin in widget.controller.plugins)
          _SettingsExpansionCard(
            title: plugin.name.trim().isNotEmpty
                ? plugin.name
                : plugin.pluginId,
            subtitle: _subtitle(context, plugin),
            trailing: _trailing(context, plugin),
            expanded: _expandedPluginUuid == plugin.uuid,
            onToggle: () => _togglePlugin(plugin.uuid),
            editor: _expandedPluginUuid == plugin.uuid
                ? _PluginEditor(
                    key: ValueKey<String>(plugin.uuid),
                    controller: widget.controller,
                    existing: plugin,
                    onSaved: _closeEditor,
                    onDeleted: _closeEditor,
                    onCancel: _closeEditor,
                  )
                : null,
          ),
      ],
    );
  }
}

final class _PluginEditor extends StatefulWidget {
  const _PluginEditor({
    required this.controller,
    required this.onSaved,
    required this.onDeleted,
    required this.onCancel,
    this.existing,
    super.key,
  });

  final DashboardSettingsController controller;
  final PluginEntry? existing;
  final VoidCallback onSaved;
  final VoidCallback onDeleted;
  final VoidCallback onCancel;

  @override
  State<_PluginEditor> createState() => _PluginEditorState();
}

/// The install source a plugin editor is working with.
enum _PluginSource { folder, zip, url }

final class _PluginEditorState extends State<_PluginEditor> {
  static const Map<_PluginSource, String> _sourceLabels = <_PluginSource, String>{
    _PluginSource.folder: 'Folder',
    _PluginSource.zip: 'Zip file',
    _PluginSource.url: 'Zip link (URL)',
  };

  late _PluginSource _source;
  late bool _enabled;

  /// The chosen folder path or zip URL (for folder/url sources).
  final TextEditingController _location = TextEditingController();

  /// A picked zip's name and base64 bytes (for the zip source).
  String? _zipName;
  String? _zipBase64;
  String? _error;
  bool _isSubmitting = false;

  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final PluginEntry? existing = widget.existing;
    _source = switch (existing?.sourceType) {
      'url' => _PluginSource.url,
      'folder' => _PluginSource.folder,
      _ => _isNew ? _PluginSource.folder : _PluginSource.zip,
    };
    _location.text = existing?.source ?? '';
    _enabled = existing?.enabled ?? true;
  }

  @override
  void dispose() {
    _location.dispose();
    super.dispose();
  }

  static _PluginSource _sourceFromLabel(String label) => _sourceLabels.entries
      .firstWhere((MapEntry<_PluginSource, String> e) => e.value == label)
      .key;

  Future<void> _pickFolder() async {
    final String? path = await file_selector.getDirectoryPath();
    if (path != null && mounted) setState(() => _location.text = path);
  }

  Future<void> _pickZip() async {
    final file_selector.XTypeGroup group = file_selector.XTypeGroup(
      label: context.tr('settings.plugins.zipArchive', 'Zip archive'),
      extensions: <String>['zip'],
    );
    final file_selector.XFile? file = await file_selector.openFile(
      acceptedTypeGroups: <file_selector.XTypeGroup>[group],
    );
    if (file == null) return;
    final Uint8List bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _zipName = file.name;
      _zipBase64 = base64Encode(bytes);
    });
  }

  /// The write payload, or null with [_error] set when the form is incomplete.
  PluginRequest? _buildRequest() {
    switch (_source) {
      case _PluginSource.folder:
        final String path = _location.text.trim();
        // On update, an unchanged folder path means "keep the installed copy".
        if (path.isEmpty && _isNew) {
          _error = context.tr(
            'settings.plugins.error.chooseFolder',
            'Choose a plugin folder.',
          );
          return null;
        }
        return PluginRequest(
          sourceType: 'folder',
          source: path.isEmpty ? null : path,
          enabled: _enabled,
        );
      case _PluginSource.url:
        final String url = _location.text.trim();
        if (url.isEmpty && _isNew) {
          _error = context.tr(
            'settings.plugins.error.enterLink',
            'Enter an https link to a zip.',
          );
          return null;
        }
        if (url.isNotEmpty && !url.toLowerCase().startsWith('https://')) {
          _error = context.tr(
            'settings.plugins.error.linkScheme',
            'The link must start with https://',
          );
          return null;
        }
        return PluginRequest(
          sourceType: 'url',
          source: url.isEmpty ? null : url,
          enabled: _enabled,
        );
      case _PluginSource.zip:
        if (_zipBase64 == null && _isNew) {
          _error = context.tr(
            'settings.plugins.error.chooseZip',
            'Choose a zip file.',
          );
          return null;
        }
        return PluginRequest(
          sourceType: 'zip',
          sourceBase64: _zipBase64,
          enabled: _enabled,
        );
    }
  }

  Future<void> _save() async {
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final PluginRequest? request = _buildRequest();
    if (request == null) {
      setState(() => _isSubmitting = false);
      return;
    }
    final bool saved = await widget.controller.savePlugin(
      existing: widget.existing,
      request: request,
    );
    if (!mounted) return;
    if (saved) {
      widget.onSaved();
      return;
    }
    setState(() {
      _error = '${widget.controller.pluginsError}';
      _isSubmitting = false;
    });
  }

  Future<void> _delete() async {
    final PluginEntry? existing = widget.existing;
    if (existing == null) return;
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool deleted = await widget.controller.deletePlugin(existing);
    if (!mounted) return;
    if (deleted) {
      // Drop any kept-alive web views for the removed plugin.
      disposePluginViews(existing.uuid);
      widget.onDeleted();
      return;
    }
    setState(() {
      _error = '${widget.controller.pluginsError}';
      _isSubmitting = false;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      if (!_isNew) _PluginManifestSummary(plugin: widget.existing!),
      AppDropdown(
        label: context.tr('settings.plugins.installFrom', 'Install from'),
        value: _sourceLabels[_source]!,
        options: _sourceLabels.values.toList(growable: false),
        optionLabels: <String, String>{
          _sourceLabels[_PluginSource.folder]!: context.tr(
            'settings.plugins.sourceFolder',
            'Folder',
          ),
          _sourceLabels[_PluginSource.zip]!: context.tr(
            'settings.plugins.sourceZip',
            'Zip file',
          ),
          _sourceLabels[_PluginSource.url]!: context.tr(
            'settings.plugins.sourceUrl',
            'Zip link (URL)',
          ),
        },
        enabled: !_isSubmitting,
        onChanged: (String value) =>
            setState(() => _source = _sourceFromLabel(value)),
      ),
      // The label sits above the whole row (not inside the field), so the
      // picker button lines up with the field box rather than the taller
      // label+field column.
      switch (_source) {
        _PluginSource.folder => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AppFieldLabel(
              context.tr('settings.plugins.folderLabel', 'Plugin folder'),
            ),
            AppFieldRow(
              field: AppTextField(
                controller: _location,
                enabled: !_isSubmitting,
                readOnly: true,
                hintText: _isNew
                    ? context.tr(
                        'settings.plugins.chooseFolderHint',
                        'Choose a folder',
                      )
                    : context.tr(
                        'settings.plugins.keepFolderHint',
                        'Leave to keep the current folder',
                      ),
                prefixIcon: const Icon(FluentIcons.folder_20_regular, size: 17),
              ),
              actions: <Widget>[
                AppIconButton(
                  outlined: true,
                  tooltip: context.tr(
                    'settings.plugins.chooseFolder',
                    'Choose folder',
                  ),
                  icon: FluentIcons.folder_open_20_regular,
                  onPressed: _isSubmitting ? null : _pickFolder,
                ),
              ],
            ),
          ],
        ),
        _PluginSource.zip => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AppFieldLabel(
              context.tr('settings.plugins.zipLabel', 'Zip file'),
            ),
            AppFieldRow(
              field: AppTextField(
                key: ValueKey<String?>(_zipName),
                initialValue:
                    _zipName ??
                    (_isNew
                        ? ''
                        : context.tr(
                            'settings.plugins.zipReplace',
                            'Choose a zip to replace',
                          )),
                enabled: !_isSubmitting,
                readOnly: true,
                hintText: context.tr(
                  'settings.plugins.zipHint',
                  'Choose a .zip',
                ),
                prefixIcon: const Icon(
                  FluentIcons.folder_zip_20_regular,
                  size: 17,
                ),
              ),
              actions: <Widget>[
                AppIconButton(
                  outlined: true,
                  tooltip: context.tr('settings.plugins.chooseZip', 'Choose zip'),
                  icon: FluentIcons.folder_open_20_regular,
                  onPressed: _isSubmitting ? null : _pickZip,
                ),
              ],
            ),
          ],
        ),
        _PluginSource.url => AppTextField(
          label: context.tr('settings.plugins.linkLabel', 'Zip link'),
          controller: _location,
          enabled: !_isSubmitting,
          hintText: 'https://example.com/plugin.zip',
          prefixIcon: const Icon(FluentIcons.link_20_regular, size: 17),
        ),
      },
      const SizedBox(height: 6),
      AppSwitchTile(
        title: context.tr('settings.plugins.enabled', 'Enabled'),
        value: _enabled,
        onChanged: _isSubmitting
            ? null
            : (bool value) => setState(() => _enabled = value),
      ),
      if (_error != null) AppFormError(error: _error!),
      const SizedBox(height: 18),
      AppButtonRow(
        children: <Widget>[
          if (!_isNew)
            TextButton(
              onPressed: _isSubmitting ? null : _delete,
              child: Text(context.tr('settings.plugins.remove', 'Remove')),
            ),
          TextButton(
            onPressed: _isSubmitting ? null : widget.onCancel,
            child: Text(context.tr('settings.plugins.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: _isSubmitting ? null : _save,
            child: Text(
              _isSubmitting
                  ? (_isNew
                        ? context.tr(
                            'settings.plugins.installing',
                            'Installing…',
                          )
                        : context.tr('settings.plugins.saving', 'Saving…'))
                  : (_isNew
                        ? context.tr('settings.plugins.installButton', 'Install')
                        : context.tr('settings.plugins.save', 'Save')),
            ),
          ),
        ],
      ),
    ],
  );
}

/// A compact, read-only summary of an installed plugin's manifest.
final class _PluginManifestSummary extends StatelessWidget {
  const _PluginManifestSummary({required this.plugin});

  final PluginEntry plugin;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<String> capabilities = <String>[
      if (plugin.capabilities['tools'] == true) 'tools',
      if (plugin.capabilities['storage'] == true) 'storage',
      if (plugin.capabilities['oauth'] is List &&
          (plugin.capabilities['oauth'] as List<Object?>).isNotEmpty)
        'oauth',
      if (plugin.capabilities['network'] is List &&
          (plugin.capabilities['network'] as List<Object?>).isNotEmpty)
        'network',
    ];
    final List<(String, String)> rows = <(String, String)>[
      (context.tr('settings.plugins.manifest.id', 'Id'), plugin.pluginId),
      if ((plugin.version ?? '').trim().isNotEmpty)
        (
          context.tr('settings.plugins.manifest.version', 'Version'),
          plugin.version!,
        ),
      if (plugin.views.isNotEmpty)
        (
          context.tr('settings.plugins.manifest.views', 'Views'),
          plugin.views.keys.join(', '),
        ),
      if (capabilities.isNotEmpty)
        (
          context.tr('settings.plugins.manifest.capabilities', 'Capabilities'),
          capabilities.join(', '),
        ),
      if (!plugin.valid && (plugin.error?.trim().isNotEmpty ?? false))
        (
          context.tr('settings.plugins.manifest.problem', 'Problem'),
          plugin.error!.trim(),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final (String label, String value) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text.rich(
                TextSpan(
                  children: <InlineSpan>[
                    TextSpan(
                      text: '$label: ',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: value),
                  ],
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

final class _SkillsSettingsPage extends StatefulWidget {
  const _SkillsSettingsPage({required this.controller});

  final DashboardSettingsController controller;

  @override
  State<_SkillsSettingsPage> createState() => _SkillsSettingsPageState();
}

final class _SkillsSettingsPageState extends State<_SkillsSettingsPage> {
  String? _expandedSkillUuid;
  bool _isCreating = false;

  void _startCreating() {
    setState(() {
      _isCreating = true;
      _expandedSkillUuid = null;
    });
  }

  void _toggleSkill(String uuid) {
    setState(() {
      _isCreating = false;
      _expandedSkillUuid = _expandedSkillUuid == uuid ? null : uuid;
    });
  }

  void _closeEditor() {
    if (!mounted) return;
    setState(() {
      _isCreating = false;
      _expandedSkillUuid = null;
    });
  }

  Future<void> _reload() async {
    _closeEditor();
    await widget.controller.loadSkills();
  }

  static String _subtitle(BuildContext context, SkillEntry skill) {
    final bool isText = skill.sourceType == 'text';
    final String detail = isText
        ? (skill.instructions ?? '').trim().replaceAll(RegExp(r'\s+'), ' ')
        : (skill.source ?? '');
    return <String>[
      isText
          ? context.tr('settings.skills.sourceText', 'Text')
          : context.tr('settings.skills.sourceFolder', 'Folder'),
      if (detail.isNotEmpty) detail,
    ].join(' · ');
  }

  static String? _trailing(BuildContext context, SkillEntry skill) {
    final String? error = skill.valid
        ? null
        : ((skill.error?.trim().isNotEmpty ?? false)
              ? skill.error!.trim()
              : context.tr('settings.skills.invalid', 'invalid'));
    return switch ((skill.enabled, error)) {
      (true, null) => null,
      (false, null) => context.tr('settings.skills.disabled', 'disabled'),
      (true, final String message) => message,
      (false, final String message) => context.tr(
        'settings.skills.disabledWithReason',
        'disabled · {reason}',
        args: <String, Object?>{'reason': message},
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final bool expandedSkillExists = widget.controller.skills.any(
      (SkillEntry skill) => skill.uuid == _expandedSkillUuid,
    );
    final bool hasOpenEditor = _isCreating || expandedSkillExists;
    return _SettingsBody(
      title: context.tr('settings.skills.title', 'Skills'),
      children: <Widget>[
        _SettingsToolbar(
          reload: _reload,
          addLabel: context.tr('settings.skills.new', 'New skill'),
          add: _startCreating,
        ),
        Text(
          context.tr(
            'settings.skills.intro',
            'Skills are instructions the assistant can load when relevant. The engine lists enabled skills to the model and reads the full SKILL.md on demand.',
          ),
        ),
        if (widget.controller.isLoadingSkills) const LinearProgressIndicator(),
        if (!hasOpenEditor && widget.controller.skillsError != null)
          AppFormError(error: widget.controller.skillsError!),
        if (!widget.controller.isLoadingSkills &&
            widget.controller.skills.isEmpty &&
            !_isCreating)
          AppEmptyMessage(
            context.tr(
              'settings.skills.empty',
              'No skills yet. Add a folder with a SKILL.md or write instructions directly.',
            ),
          ),
        if (_isCreating)
          _SettingsExpansionCard(
            title: context.tr('settings.skills.new', 'New skill'),
            subtitle: context.tr(
              'settings.skills.newSubtitle',
              'Add a skill folder or write instructions',
            ),
            trailing: context.tr('settings.skills.unsaved', 'unsaved'),
            expanded: true,
            onToggle: _closeEditor,
            editor: _SkillEditor(
              key: const ValueKey<String>('new-skill'),
              controller: widget.controller,
              onSaved: _closeEditor,
              onDeleted: _closeEditor,
              onCancel: _closeEditor,
            ),
          ),
        for (final SkillEntry skill in widget.controller.skills)
          _SettingsExpansionCard(
            title: skill.alias?.trim().isNotEmpty ?? false
                ? skill.alias!
                : skill.name,
            subtitle: _subtitle(context, skill),
            trailing: _trailing(context, skill),
            expanded: _expandedSkillUuid == skill.uuid,
            onToggle: () => _toggleSkill(skill.uuid),
            editor: _expandedSkillUuid == skill.uuid
                ? _SkillEditor(
                    key: ValueKey<String>(skill.uuid),
                    controller: widget.controller,
                    existing: skill,
                    onSaved: _closeEditor,
                    onDeleted: _closeEditor,
                    onCancel: _closeEditor,
                  )
                : null,
          ),
      ],
    );
  }
}

final class _SkillEditor extends StatefulWidget {
  const _SkillEditor({
    required this.controller,
    required this.onSaved,
    required this.onDeleted,
    required this.onCancel,
    this.existing,
    super.key,
  });

  final DashboardSettingsController controller;
  final SkillEntry? existing;
  final VoidCallback onSaved;
  final VoidCallback onDeleted;
  final VoidCallback onCancel;

  @override
  State<_SkillEditor> createState() => _SkillEditorState();
}

final class _SkillEditorState extends State<_SkillEditor> {
  static const List<String> _sourceTypeLabels = <String>['Folder', 'Text'];

  late final TextEditingController _name;
  late final TextEditingController _alias;
  late final TextEditingController _description;
  late final TextEditingController _source;
  late final TextEditingController _instructions;
  late bool _isText;
  late bool _enabled;
  String? _error;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    final SkillEntry? existing = widget.existing;
    _name = TextEditingController(text: existing?.name);
    _alias = TextEditingController(text: existing?.alias);
    _description = TextEditingController(text: existing?.description);
    _source = TextEditingController(text: existing?.source);
    _instructions = TextEditingController(text: existing?.instructions);
    _isText = existing?.sourceType == 'text';
    _enabled = existing?.enabled ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _alias.dispose();
    _description.dispose();
    _source.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String? problem = _name.text.trim().isEmpty
        ? context.tr('settings.skills.error.name', 'Name is required.')
        : _isText
        ? (_instructions.text.trim().isEmpty
              ? context.tr(
                  'settings.skills.error.instructions',
                  'Instructions are required.',
                )
              : null)
        : (_source.text.trim().isEmpty
              ? context.tr(
                  'settings.skills.error.folder',
                  'Folder path is required.',
                )
              : null);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool saved = await widget.controller.saveSkill(
      existing: widget.existing,
      request: SkillRequest(
        name: _name.text.trim(),
        alias: _nullIfEmpty(_alias.text),
        description: _nullIfEmpty(_description.text),
        sourceType: _isText ? 'text' : 'folder',
        source: _isText ? null : _source.text.trim(),
        instructions: _isText ? _instructions.text.trim() : null,
        enabled: _enabled,
      ),
    );
    if (!mounted) return;
    if (saved) {
      widget.onSaved();
      return;
    }
    setState(() {
      _error = '${widget.controller.skillsError}';
      _isSubmitting = false;
    });
  }

  Future<void> _delete() async {
    final SkillEntry? existing = widget.existing;
    if (existing == null) return;
    setState(() {
      _error = null;
      _isSubmitting = true;
    });
    final bool deleted = await widget.controller.deleteSkill(existing);
    if (!mounted) return;
    if (deleted) {
      widget.onDeleted();
      return;
    }
    setState(() {
      _error = '${widget.controller.skillsError}';
      _isSubmitting = false;
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      AppTextField(
        label: context.tr('settings.skills.name', 'Name'),
        controller: _name,
        enabled: !_isSubmitting,
        hintText: context.tr(
          'settings.skills.nameHint',
          'Letters, digits, . _ - (max 64)',
        ),
      ),
      AppTextField(
        label: context.tr('settings.skills.alias', 'Alias'),
        controller: _alias,
        enabled: !_isSubmitting,
        hintText: context.tr(
          'settings.skills.aliasHint',
          'Optional display name',
        ),
      ),
      AppTextField(
        label: context.tr('settings.skills.description', 'Description'),
        controller: _description,
        enabled: !_isSubmitting,
        minLines: 2,
        maxLines: 4,
        hintText: _isText
            ? context.tr(
                'settings.skills.descriptionText',
                'Tell the model when to use this skill',
              )
            : context.tr(
                'settings.skills.descriptionFolder',
                'Filled from SKILL.md when left blank',
              ),
      ),
      AppDropdown(
        label: context.tr('settings.skills.sourceType', 'Source Type'),
        value: _isText ? 'Text' : 'Folder',
        options: _sourceTypeLabels,
        optionLabels: <String, String>{
          'Folder': context.tr('settings.skills.sourceFolder', 'Folder'),
          'Text': context.tr('settings.skills.sourceText', 'Text'),
        },
        enabled: !_isSubmitting,
        onChanged: (String value) => setState(() => _isText = value == 'Text'),
      ),
      if (_isText) ...<Widget>[
        AppTextField(
          label: context.tr('settings.skills.instructions', 'Instructions'),
          controller: _instructions,
          enabled: !_isSubmitting,
          minLines: 6,
          maxLines: 14,
          maxLength: 20000,
          hintText: context.tr(
            'settings.skills.instructionsHint',
            'Write the skill instructions',
          ),
        ),
      ] else ...<Widget>[
        AppTextField(
          label: context.tr('settings.skills.folderPath', 'Folder path'),
          controller: _source,
          enabled: !_isSubmitting,
          hintText: context.tr(
            'settings.skills.folderPathHint',
            'Folder containing SKILL.md',
          ),
        ),
      ],
      const SizedBox(height: 6),
      AppSwitchTile(
        title: context.tr('settings.skills.enabled', 'Enabled'),
        value: _enabled,
        onChanged: _isSubmitting
            ? null
            : (bool value) => setState(() => _enabled = value),
      ),
      if (_error != null) AppFormError(error: _error!),
      const SizedBox(height: 18),
      AppButtonRow(
        children: <Widget>[
          if (widget.existing != null)
            TextButton(
              onPressed: _isSubmitting ? null : _delete,
              child: Text(context.tr('settings.skills.delete', 'Delete')),
            ),
          TextButton(
            onPressed: _isSubmitting ? null : widget.onCancel,
            child: Text(context.tr('settings.skills.cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: _isSubmitting ? null : _save,
            child: Text(
              _isSubmitting
                  ? context.tr('settings.skills.saving', 'Saving…')
                  : context.tr('settings.skills.save', 'Save'),
            ),
          ),
        ],
      ),
    ],
  );
}

final class _AboutSettingsPage extends StatelessWidget {
  const _AboutSettingsPage();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) =>
        SingleChildScrollView(
          // 10.5 top so the centred "About" title lines up vertically with the
          // other panels' AppPanelHeader titles (a 48 dp header centres its
          // title at 10.5).
          padding: const EdgeInsets.fromLTRB(24, 10.5, 24, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 750,
                minHeight: constraints.maxHeight > 60
                    ? constraints.maxHeight - 60
                    : 0,
              ),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        const Icon(FluentIcons.info_20_regular),
                        const SizedBox(width: 6),
                        Text(
                          context.tr('settings.about.title', 'About'),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    Expanded(
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Align(
                              alignment: Alignment.center,
                              child: SizedBox.square(
                                dimension: 88,
                                child: SvgPicture.asset(
                                  'windows/runner/resources/icon_title.svg',
                                  fit: BoxFit.contain,
                                  colorFilter: ColorFilter.mode(
                                    Theme.of(context).colorScheme.onSurface,
                                    BlendMode.srcIn,
                                  ),
                                  semanticsLabel: context.tr(
                                    'settings.about.logo',
                                    'Subconscious logo',
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Subconscious',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 40),
                            Text(
                              context.tr(
                                'settings.about.description',
                                'Subconscious is a distributed agentic AI app that allows you to create AI agents that run everywhere on every device at the same time.',
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 20),
                            const _CopyLink(
                              label: 'Subconscious.chat',
                              value: 'https://subconscious.chat/',
                            ),
                            _CopyLink(
                              label: context.tr(
                                'settings.about.license',
                                'View License',
                              ),
                              value: 'https://github.com/Ancilla-Company/Subconscious/blob/main/LICENSE',
                            ),
                            _CopyLink(
                              label: context.tr(
                                'settings.about.reportIssue',
                                'Report an Issue',
                              ),
                              value: 'https://github.com/Ancilla-Company/Subconscious/issues',
                            ),
                            const SizedBox(height: 16),
                            Text(
                              context.tr(
                                'settings.about.version',
                                'Version: {version}',
                                args: <String, Object?>{'version': 'v0.1.0'},
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 14),
                            const Text(
                              '© 2026 Subconscious',
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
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

final class _SettingsToolbar extends StatelessWidget {
  const _SettingsToolbar({
    required this.addLabel,
    required this.add,
    this.reload,
  });

  final String addLabel;
  final VoidCallback add;
  final VoidCallback? reload;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Wrap(
      alignment: WrapAlignment.end,
      spacing: 10,
      runSpacing: 8,
      children: <Widget>[
        if (reload != null)
          OutlinedButton.icon(
            onPressed: reload,
            icon: const Icon(FluentIcons.arrow_clockwise_20_regular, size: 16),
            label: Text(context.tr('settings.models.reload', 'Reload')),
          ),
        FilledButton.icon(
          onPressed: add,
          icon: const Icon(FluentIcons.add_20_regular, size: 16),
          label: Text(addLabel),
        ),
      ],
    ),
  );
}

final class _CopyLink extends StatelessWidget {
  const _CopyLink({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () async {
      await Clipboard.setData(ClipboardData(text: value));
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr(
            'settings.about.linkCopied',
            '{label} link copied',
            args: <String, Object?>{'label': label},
          ),
        );
      }
    },
    child: Text(label),
  );
}

String? _nullIfEmpty(String value) {
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

final class _DataDirectoryField extends StatelessWidget {
  const _DataDirectoryField();

  @override
  Widget build(BuildContext context) {
    const bool preferDev = bool.fromEnvironment('SUBCONSCIOUS_ENGINE_DEV');
    final String? path = engineDataDirectory(preferDev: preferDev);
    return AppFieldRow(
      field: AppTextField(
        key: ValueKey<String?>(path),
        initialValue:
            path ??
            context.tr(
              'settings.dataFolder.unavailable',
              'Unavailable on this platform',
            ),
        readOnly: true,
        height: 32,
        prefixIcon: const Icon(FluentIcons.folder_20_regular, size: 17),
      ),
      actions: <Widget>[
        AppIconButton(
          outlined: true,
          tooltip: context.tr(
            'settings.dataFolder.copy',
            'Copy data folder path',
          ),
          icon: FluentIcons.copy_20_regular,
          onPressed: path == null
              ? null
              : () async {
                  await Clipboard.setData(ClipboardData(text: path));
                  if (context.mounted) {
                    showAppSnack(
                      context,
                      context.tr(
                        'settings.dataFolder.copied',
                        'Data folder path copied',
                      ),
                    );
                  }
                },
        ),
        AppIconButton(
          outlined: true,
          tooltip: context.tr('settings.dataFolder.open', 'Open data folder'),
          icon: FluentIcons.folder_open_20_regular,
          onPressed: path == null
              ? null
              : () async {
                  try {
                    await openEngineDataDirectory(path);
                  } on Object catch (error) {
                    if (context.mounted) {
                      showAppSnack(context, '$error');
                    }
                  }
                },
        ),
      ],
    );
  }
}

final class _JoiningTokenField extends StatelessWidget {
  const _JoiningTokenField({required this.token});

  final String? token;

  @override
  Widget build(BuildContext context) => AppFieldRow(
    field: AppTextField(
      key: ValueKey<String?>(token),
      initialValue:
          token ??
          context.tr(
            'settings.lan.tokenUnavailable',
            'Unavailable while the engine is disconnected',
          ),
      readOnly: true,
      height: 32,
      prefixIcon: const Icon(FluentIcons.key_20_regular, size: 17),
    ),
    actions: <Widget>[
      AppIconButton(
        outlined: true,
        tooltip: context.tr('settings.lan.copyToken', 'Copy joining token'),
        icon: FluentIcons.copy_20_regular,
        onPressed: token == null
            ? null
            : () async {
                await Clipboard.setData(ClipboardData(text: token!));
                if (context.mounted) {
                  showAppSnack(
                    context,
                    context.tr(
                      'settings.lan.tokenCopied',
                      'Joining token copied',
                    ),
                  );
                }
              },
      ),
    ],
  );
}
