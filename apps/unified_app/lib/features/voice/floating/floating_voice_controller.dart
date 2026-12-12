import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart' show trs;

import '../../../app_client.dart';
import '../../chat/engine_llm_provider.dart';
import '../../dashboard/controller/dashboard_controller.dart';
import '../../settings/controller/settings_controller.dart';
import '../voice_controller.dart';
import '../voice_io.dart';
import 'floating_voice_platform.dart';

/// The floating hold-to-talk button that sits over every app (Android only).
///
/// The button itself is drawn by a foreground service in its own window; this
/// controller runs in the app and does the work: it records while the button
/// is held, transcribes the recording with the engine's speech-to-text model
/// and sends the transcript to the chat thread open in the app, like a voice
/// message from the composer.
///
/// The button is shown while the "Floating voice button" setting is on, the
/// engine offers a speech-to-text model, and the user allowed the app to
/// display over other apps.
final class FloatingVoiceController extends ChangeNotifier
    with WidgetsBindingObserver
    implements FloatingVoiceEvents {
  FloatingVoiceController({
    required this.settings,
    required Listenable connection,
    required EngineRepository? Function() repository,
    required Future<void> Function(String text) send,
    required this.platform,
    required FloatingVoiceLook Function(DashboardSettingsController settings)
    look,
    MicCapture Function()? micFactory,
    bool Function()? isForeground,
  }) : _connection = connection,
       _repository = repository,
       _sendText = send,
       _look = look,
       _micFactory = micFactory ?? RecordMicCapture.new,
       _isForeground =
           isForeground ??
           (() =>
               WidgetsBinding.instance.lifecycleState ==
               AppLifecycleState.resumed) {
    _voice = VoiceController(
      repository: () =>
          _repository() ??
          (throw StateError('The Subconscious engine is not connected.')),
      micFactory: _micFactory,
    )..onError = (String message) => unawaited(platform.notify(message));
    _voice.addListener(_pushState);
  }

  /// The button for the app's dashboard: sends to the thread open there.
  factory FloatingVoiceController.forDashboard(
    DashboardController dashboard, {
    required FloatingVoicePlatform platform,
    required FloatingVoiceLook Function(DashboardSettingsController settings)
    look,
  }) {
    late final FloatingVoiceController controller;
    controller = FloatingVoiceController(
      settings: dashboard.settings,
      connection: dashboard,
      repository: () => dashboard.isConnected ? dashboard.repository : null,
      send: (String text) => sendToOpenChat(
        dashboard,
        text,
        onTurnError: (Object error) => unawaited(
          controller.platform.notify(
            trs(
              'voice.sendFailed',
              "Couldn't send the message: {error}",
              args: <String, Object?>{'error': error},
            ),
          ),
        ),
      ),
      platform: platform,
      look: look,
    );
    return controller;
  }

  /// True on the clients that can show a button over other apps.
  static bool get isSupported => AppClient.isAndroidApp;

  final DashboardSettingsController settings;
  final FloatingVoicePlatform platform;
  final Listenable _connection;
  final EngineRepository? Function() _repository;
  final Future<void> Function(String text) _sendText;
  final FloatingVoiceLook Function(DashboardSettingsController settings) _look;
  final MicCapture Function() _micFactory;
  final bool Function() _isForeground;
  late final VoiceController _voice;

  /// Null until checked.
  bool? hasOverlayPermission;

  /// True once the models were loaded at least once.
  bool modelsLoaded = false;

  /// Shown under the setting: why the button is not showing.
  String? problem;

  /// True while the button is on screen.
  bool showing = false;

  bool _sending = false;
  bool _micDenied = false;
  bool _started = false;
  bool _disposed = false;
  EngineRepository? _modelsFrom;
  Future<void>? _dictationStart;
  FloatingVoiceLook? _shownLook;

  // Serialises [_sync] so overlapping calls never race show/hide.
  Future<void> _syncChain = Future<void>.value();
  bool _syncQueued = false;

  bool get enabled => settings.voiceButtonEnabled;

  /// True when the engine has a model that turns speech into text.
  bool get speechAvailable => _voice.canDictate;

  /// Completes when every requested show/hide has been applied (tests).
  @visibleForTesting
  Future<void> get settled async {
    Future<void> last;
    do {
      last = _syncChain;
      await last;
    } while (!identical(last, _syncChain));
  }

  void start() {
    if (_started) return;
    _started = true;
    platform.events = this;
    _connection.addListener(_onConnectionChanged);
    settings.addListener(_requestSync);
    WidgetsBinding.instance.addObserver(this);
    _onConnectionChanged();
    _requestSync();
  }

  /// Turns the button on or off from the settings page. Turning it on asks
  /// for the "display over other apps" permission when it is missing.
  Future<void> setEnabled(bool value) async {
    _micDenied = false;
    problem = null;
    await settings.updateGeneralSetting(
      DashboardSettingsController.voiceButtonKey,
      value ? 'true' : 'false',
    );
    if (value && !await platform.canDrawOverlays()) {
      hasOverlayPermission = false;
      notifyListeners();
      await platform.openOverlaySettings();
    }
    _requestSync();
  }

  Future<void> openOverlaySettings() => platform.openOverlaySettings();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the system permission page, or the app came to the front.
    if (state == AppLifecycleState.resumed) _requestSync();
  }

  void _onConnectionChanged() {
    final EngineRepository? repository = _repository();
    if (repository != null && !identical(repository, _modelsFrom)) {
      _modelsFrom = repository;
      unawaited(_loadModels(repository));
    }
    if (repository == null) _modelsFrom = null;
  }

  /// Reloads the model list, for example after a speech model was added.
  Future<void> refreshModels() async {
    final EngineRepository? repository = _repository();
    if (repository != null) await _loadModels(repository);
  }

  Future<void> _loadModels(EngineRepository repository) async {
    try {
      final List<ModelInfo> models = await repository.listModels();
      if (_disposed || !identical(repository, _repository())) return;
      _voice.models = models;
      modelsLoaded = true;
      notifyListeners();
    } on Object {
      // Keep the last list; the next connection tries again.
    }
    _requestSync();
  }

  void _requestSync() {
    if (_disposed || _syncQueued) return;
    _syncQueued = true;
    _syncChain = _syncChain.then((_) {
      _syncQueued = false;
      return _sync();
    });
  }

  Future<void> _sync() async {
    if (_disposed) return;
    try {
      final bool wanted = enabled && speechAvailable;
      if (!wanted) {
        problem = null;
        await _hide();
        return;
      }
      hasOverlayPermission = await platform.canDrawOverlays();
      if (hasOverlayPermission != true) {
        await _hide();
        return;
      }
      // Android only lets a foreground service use the microphone when it
      // was started while the app was in front.
      if (!showing && !_isForeground()) return;
      if (!showing) {
        if (_micDenied) return;
        final MicCapture mic = _micFactory();
        final bool granted;
        try {
          granted = await mic.ensurePermission();
        } finally {
          await mic.dispose();
        }
        if (!granted) {
          _micDenied = true;
          problem = trs('voice.micDenied', 'Microphone access was not granted.');
          return;
        }
      }
      final FloatingVoiceLook look = _look(settings);
      if (!showing || look != _shownLook) {
        await platform.show(look);
        _shownLook = look;
        showing = true;
        problem = null;
        await _pushStateNow();
      }
    } on Object catch (error) {
      problem = trs(
        'voice.showButtonFailed',
        "Couldn't show the voice button: {error}",
        args: <String, Object?>{'error': error},
      );
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _hide() async {
    if (!showing) return;
    showing = false;
    _shownLook = null;
    await _voice.cancelDictation();
    await platform.hide();
  }

  // ---- the button ---------------------------------------------------------

  @override
  void onHoldStart() {
    if (_sending ||
        _dictationStart != null ||
        _voice.dictation != DictationState.idle) {
      return;
    }
    _dictationStart = _voice.startDictation().whenComplete(
      () => _dictationStart = null,
    );
  }

  @override
  void onHoldEnd() => unawaited(_finish());

  @override
  void onHoldCancel() => unawaited(_cancel());

  @override
  void onTurnedOff() => unawaited(setEnabled(false));

  @override
  void onOverlayClosed() {
    if (!showing) return;
    showing = false;
    _shownLook = null;
    // Shows it again the next time the app is in front, if still wanted.
    _requestSync();
  }

  Future<void> _cancel() async {
    await _dictationStart;
    await _voice.cancelDictation();
  }

  Future<void> _finish() async {
    await _dictationStart;
    if (_voice.dictation != DictationState.recording) return;
    _sending = true;
    _pushState();
    try {
      final String? text = (await _voice.finishDictation())?.trim();
      if (text == null || text.isEmpty) return;
      await _sendText(text);
      await platform.notify(
        trs(
          'voice.sent',
          'Sent: {text}',
          args: <String, Object?>{'text': text},
        ),
      );
    } on Object catch (error) {
      await platform.notify(
        trs(
          'voice.sendFailed',
          "Couldn't send the message: {error}",
          args: <String, Object?>{'error': error},
        ),
      );
    } finally {
      _sending = false;
      _pushState();
    }
  }

  void _pushState() => unawaited(_pushStateNow());

  Future<void> _pushStateNow() async {
    if (!showing) return;
    try {
      await platform.setState(
        recording: _voice.dictation == DictationState.recording,
        busy: _sending || _voice.dictation == DictationState.transcribing,
      );
    } on Object {
      // The overlay went away; the next sync shows it again.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    platform.events = null;
    if (_started) {
      _connection.removeListener(_onConnectionChanged);
      settings.removeListener(_requestSync);
      WidgetsBinding.instance.removeObserver(this);
    }
    _voice
      ..removeListener(_pushState)
      ..dispose();
    super.dispose();
  }
}

/// Sends [text] to the thread open in the app, as the composer would: it
/// guides a running turn, or starts a new turn (creating the draft thread
/// first). Completes once the message is on its way; the reply arrives in the
/// app and a failure of the turn goes to [onTurnError].
Future<void> sendToOpenChat(
  DashboardController dashboard,
  String text, {
  required void Function(Object error) onTurnError,
}) async {
  EngineLlmProvider? provider = dashboard.chatProvider;
  if (provider == null || !dashboard.isConnected) {
    throw StateError(
      trs('voice.noChat', 'Open Subconscious and choose a chat first.'),
    );
  }
  if (provider.isBusy) {
    // The agent is still working: guide the running turn.
    if (!provider.sendSteeringMessage(text, onError: onTurnError)) {
      throw StateError(
        trs('voice.turnNotTakingInput', 'The running turn is not taking input.'),
      );
    }
    return;
  }
  if (dashboard.selectedThread == null) {
    provider = await dashboard.materializeThreadDraft(text);
  }
  unawaited(provider.runTurn(text).catchError(onTurnError));
}
