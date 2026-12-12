import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../voice/earcons.dart';
import '../../voice/voice_controller.dart';

/// Where dictated text goes: the text editor that is showing the file.
///
/// An editor attaches itself when it is built and detaches when it goes away.
/// Detaching names the owner, because a replaced editor (the file was reloaded
/// from disk) is disposed after its successor has attached.
final class EditorInsertion {
  Object? _owner;
  void Function(String text)? _insert;

  bool get isAttached => _insert != null;

  void attach(Object owner, void Function(String text) insert) {
    _owner = owner;
    _insert = insert;
  }

  void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _insert = null;
  }

  /// Inserts [text] at the caret. False when no editor is attached.
  bool insert(String text) {
    final void Function(String text)? insert = _insert;
    if (insert == null) return false;
    insert(text);
    return true;
  }
}

/// [value] with the dictated [text] at the caret (replacing a selection). A
/// space is added first when the caret follows a word, so dictating twice does
/// not run the sentences together.
TextEditingValue insertDictatedText(TextEditingValue value, String text) {
  final String spoken = text.trim();
  if (spoken.isEmpty) return value;
  final String source = value.text;
  final TextSelection selection = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: source.length);
  final int start = selection.start.clamp(0, source.length);
  final int end = selection.end.clamp(start, source.length);
  final bool needsSpace =
      start > 0 && !RegExp(r'\s').hasMatch(source[start - 1]);
  final String inserted = needsSpace ? ' $spoken' : spoken;
  return TextEditingValue(
    text: source.replaceRange(start, end, inserted),
    selection: TextSelection.collapsed(offset: start + inserted.length),
  );
}

/// Dictation for the file editor: records, transcribes with the engine's
/// speech-to-text model and puts the words into the file being edited.
///
/// What is offered comes from the models the engine reports, as in the chat
/// composer. With no such model (or no engine) [available] is false and the
/// editor shows no microphone.
final class EditorDictation extends ChangeNotifier {
  EditorDictation({
    required this.repository,
    required this.onMessage,
    VoiceController Function(EngineRepository Function() repository)?
    voiceFactory,
  }) {
    final VoiceController Function(EngineRepository Function()) make =
        voiceFactory ??
        (EngineRepository Function() repository) =>
            VoiceController(repository: repository, earcons: ToneEarcons());
    _voice = make(() => repository()!)
      ..onError = onMessage
      ..addListener(notifyListeners);
  }

  final EngineRepository? Function() repository;

  /// Reports a failure, or a notice, to the user.
  final void Function(String message) onMessage;

  late final VoiceController _voice;
  EngineRepository? _modelsFor;
  int _loadVersion = 0;
  EditorInsertion? _target;
  Future<void>? _starting;
  bool _disposed = false;

  /// A speech-to-text model is set up on the connected engine.
  bool get available => repository() != null && _voice.canDictate;

  DictationState get state => _voice.dictation;

  bool get isRecording => state == DictationState.recording;

  /// True from the tap until the microphone is open, and while recording.
  bool get isBusy =>
      _starting != null ||
      state == DictationState.recording ||
      state == DictationState.transcribing;

  /// Loads the engine's models when the connected engine is new to this
  /// object. Never throws: dictation is simply not offered without models.
  Future<void> refreshModels() async {
    final EngineRepository? engine = repository();
    if (engine == null) {
      _modelsFor = null;
      _voice.models = const <ModelInfo>[];
      return;
    }
    if (identical(engine, _modelsFor)) return;
    _modelsFor = engine;
    final int version = ++_loadVersion;
    try {
      final List<ModelInfo> models = await engine.listModels();
      if (_disposed || version != _loadVersion) return;
      _voice.models = models;
    } on Object {
      // No models, no microphone. It is tried again with the next engine
      // connection, not on every change of the dashboard.
    }
  }

  /// A tap on the microphone: the first starts recording into [target], the
  /// next stops it and inserts the transcript.
  Future<void> toggle(EditorInsertion target) async {
    if (state == DictationState.transcribing) return;
    if (isRecording) {
      await _finish();
      return;
    }
    if (_starting != null || !available) return;
    _target = target;
    final Future<void> starting = _voice.startDictation();
    _starting = starting;
    try {
      await starting;
    } finally {
      if (identical(_starting, starting)) _starting = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _finish() async {
    final EditorInsertion? target = _target;
    _target = null;
    final String? text = await _voice.finishDictation();
    if (_disposed || text == null || text.trim().isEmpty) return;
    if (target != null && target.insert(text)) return;
    // The file was closed or switched away while the words were being
    // transcribed. Keep them rather than lose them.
    await Clipboard.setData(ClipboardData(text: text.trim()));
    onMessage(
      trs(
        'editor.dictation.closedEarly',
        'The file was closed before the dictation finished. '
            'The text is on your clipboard.',
      ),
    );
  }

  /// Stops recording and drops the audio.
  Future<void> cancel() async {
    _target = null;
    await _starting;
    await _voice.cancelDictation();
  }

  @override
  void dispose() {
    _disposed = true;
    _voice.removeListener(notifyListeners);
    _voice.dispose();
    super.dispose();
  }
}
