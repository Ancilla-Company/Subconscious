import 'package:core_business_logic/core_business_logic.dart' show WireFrame;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:shared_ui_kit/shared_ui_kit.dart' show trs;


/// The engine frame that reports the meeting recorder (contracts.md, section 7).
const String meetingStateFrame = 'meeting.state';

/// The frame this client sends to start, stop or dismiss a recording, or to
/// choose the folder it is saved in.
const String meetingControlFrame = 'meeting.control';

/// The engine frame that asks this client to show the island again after the
/// user hid it (the tray menu's "Show meeting recorder controls"). Its `data`
/// is empty: the island shows the latest `meeting.state`.
const String meetingShowFrame = 'meeting.show';

/// Where the meeting recorder stands. Every phase but [idle] shows the island.
enum MeetingPhase {
  idle,
  detected,
  recording,
  saving,
  saved,
  error;

  static MeetingPhase? parse(Object? value) => switch (value) {
    'idle' => MeetingPhase.idle,
    'detected' => MeetingPhase.detected,
    'recording' => MeetingPhase.recording,
    'saving' => MeetingPhase.saving,
    'saved' => MeetingPhase.saved,
    'error' => MeetingPhase.error,
    // An unknown phase is not guessed at: the frame is ignored.
    _ => null,
  };
}

/// What the user can ask of the recorder from the island.
enum MeetingControlAction {
  start,
  stop,
  dismiss,
  selectFolder,

  /// Stop listening for a while, and listen again (the notes carry on).
  pause,
  resume,

  /// Open the saved notes file, or the folder it is in.
  openFile,
  openFolder,

  /// Hide the island window while the recording carries on. It only travels
  /// from the island's window to the app's main engine and is never sent to
  /// the engine as a `meeting.control`.
  hide,

  /// Open the system folder dialog in the main app; the folder it returns is
  /// sent as `select_folder`. Local only, like [hide].
  browse;

  /// The value of `data.action` on the wire (for `hide` and `browse`, on the
  /// runner message only).
  String get wire => switch (this) {
    MeetingControlAction.start => 'start',
    MeetingControlAction.stop => 'stop',
    MeetingControlAction.dismiss => 'dismiss',
    MeetingControlAction.selectFolder => 'select_folder',
    MeetingControlAction.pause => 'pause',
    MeetingControlAction.resume => 'resume',
    MeetingControlAction.openFile => 'open_file',
    MeetingControlAction.openFolder => 'open_folder',
    MeetingControlAction.hide => 'hide',
    MeetingControlAction.browse => 'browse',
  };

  /// True for an action that stays in this app and never reaches the engine.
  bool get isLocalOnly =>
      this == MeetingControlAction.hide || this == MeetingControlAction.browse;

  static MeetingControlAction? parse(Object? value) => switch (value) {
    'start' => MeetingControlAction.start,
    'stop' => MeetingControlAction.stop,
    'dismiss' => MeetingControlAction.dismiss,
    'select_folder' => MeetingControlAction.selectFolder,
    'pause' => MeetingControlAction.pause,
    'resume' => MeetingControlAction.resume,
    'open_file' => MeetingControlAction.openFile,
    'open_folder' => MeetingControlAction.openFolder,
    'hide' => MeetingControlAction.hide,
    'browse' => MeetingControlAction.browse,
    _ => null,
  };
}

/// One `meeting.control` request: the action and, for `start` and
/// `select_folder`, the folder it is about (null for `select_folder` means
/// the default folder).
final class MeetingControl {
  const MeetingControl(this.action, {this.folder});

  /// Reads the map [toMap] wrote (it travels from the island's engine through
  /// the runner to the main engine).
  static MeetingControl? tryFromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final MeetingControlAction? action = MeetingControlAction.parse(
      raw['action'],
    );
    if (action == null) return null;
    final Object? folder = raw['folder'];
    return MeetingControl(
      action,
      folder: folder is String && folder.isNotEmpty ? folder : null,
    );
  }

  final MeetingControlAction action;
  final String? folder;

  /// The `data` of the `meeting.control` frame (also the runner message).
  /// `select_folder` always carries `folder`, null meaning the default.
  Map<String, Object?> toMap() => <String, Object?>{
    'action': action.wire,
    if (folder != null || action == MeetingControlAction.selectFolder)
      'folder': folder,
  };

  @override
  bool operator ==(Object other) =>
      other is MeetingControl && other.action == action && other.folder == folder;

  @override
  int get hashCode => Object.hash(action, folder);
}

/// A folder the recording can be saved in (an entry of `folders`).
final class MeetingFolder {
  const MeetingFolder({
    required this.path,
    this.isDefault = false,
    this.temporary = false,
  });

  static MeetingFolder? tryFromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final String path = _text(raw['path']);
    if (path.isEmpty) return null;
    return MeetingFolder(
      path: path,
      isDefault: raw['default'] == true,
      temporary: raw['temporary'] == true,
    );
  }

  final String path;
  final bool isDefault;
  final bool temporary;

  Map<String, Object?> toMap() => <String, Object?>{
    'path': path,
    'default': isDefault,
    'temporary': temporary,
  };

  @override
  bool operator ==(Object other) =>
      other is MeetingFolder &&
      other.path == path &&
      other.isDefault == isDefault &&
      other.temporary == temporary;

  @override
  int get hashCode => Object.hash(path, isDefault, temporary);
}

/// Splits a folder path into its last folder name and the path above it
/// (without the trailing separator). Works with `\` and `/`.
({String name, String parent}) splitFolderPath(String path) {
  String trimmed = path.trim();
  while (trimmed.length > 1 &&
      (trimmed.endsWith('\\') || trimmed.endsWith('/'))) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  final int cut = trimmed.lastIndexOf(RegExp(r'[\\/]'));
  if (cut < 0) return (name: trimmed, parent: '');
  final String name = trimmed.substring(cut + 1);
  if (name.isEmpty) return (name: trimmed, parent: '');
  String parent = trimmed.substring(0, cut);
  // "/Users" keeps its root, "C:" becomes "C:\" again.
  if (parent.isEmpty) parent = trimmed.substring(0, 1);
  if (parent.length == 2 && parent.endsWith(':')) {
    parent = '$parent${trimmed[cut]}';
  }
  return (name: name, parent: parent);
}

/// One `meeting.state` frame: the whole state of the recorder, sent by the
/// engine on every change.
final class MeetingState {
  const MeetingState({
    required this.phase,
    this.app = '',
    this.folder = '',
    this.selectedFolder,
    this.defaultFolder,
    this.folders = const <MeetingFolder>[],
    this.temporary = false,
    this.startedAt,
    this.elapsedSeconds = 0,
    this.segments = 0,
    this.fileName = '',
    this.savedLocation = '',
    this.message = '',
    this.recordsOthers = false,
    this.paused = false,
    this.filePath = '',
  });

  /// Reads a frame, or returns null when it is not a usable recorder frame
  /// (another type, or a missing or unknown `state`).
  static MeetingState? tryFromFrame(WireFrame frame) {
    if (frame.type != meetingStateFrame) return null;
    return tryFromMap(frame.data);
  }

  /// Reads the `data` of a frame. The island's own engine gets the same map
  /// back from [toMap].
  static MeetingState? tryFromMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final MeetingPhase? phase = MeetingPhase.parse(raw['state']);
    if (phase == null) return null;
    final Object? folders = raw['folders'];
    return MeetingState(
      phase: phase,
      app: _text(raw['app']),
      folder: _text(raw['folder']),
      selectedFolder: _optionalText(raw['selected_folder']),
      defaultFolder: _optionalText(raw['default_folder']),
      folders: folders is List<Object?>
          ? <MeetingFolder>[
              for (final Object? item in folders) ?MeetingFolder.tryFromMap(item),
            ]
          : const <MeetingFolder>[],
      temporary: raw['location'] == 'temporary',
      startedAt: _time(raw['started_at']),
      elapsedSeconds: _count(raw['elapsed_seconds']),
      segments: _count(raw['segments']),
      fileName: _text(raw['file_name']),
      savedLocation: _text(raw['saved_location']),
      message: _text(raw['message']),
      recordsOthers: raw['records_others'] == true,
      paused: raw['paused'] == true,
      filePath: _text(raw['file_path']),
    );
  }
  final MeetingPhase phase;

  /// The meeting app that is using the microphone ("Zoom"); empty if unknown
  /// (or when the recording was started by hand).
  final String app;

  /// The folder the next (or current) recording uses: [selectedFolder] when
  /// the user picked one, else [defaultFolder].
  final String folder;

  /// The folder the user picked in the island; null while the default is used.
  final String? selectedFolder;

  /// The folder used when the user does not choose one.
  final String? defaultFolder;

  /// The picker's list: the default first, then folders used before.
  final List<MeetingFolder> folders;

  /// The folder is a temporary one (`location: temporary`).
  final bool temporary;

  /// When the recording began (UTC); null unless recording.
  final DateTime? startedAt;

  /// A snapshot of the recording time; the island ticks from [startedAt].
  final int elapsedSeconds;
  final int segments;
  final String fileName;
  final String savedLocation;
  final String message;
  final bool recordsOthers;

  /// Note taking is paused: the microphone is closed and the clock stands still.
  final bool paused;

  /// The full path of the notes file (while taking notes and once saved).
  final String filePath;

  /// Taking notes and not paused.
  bool get isListening => isRecording && !paused;

  bool get isIdle => phase == MeetingPhase.idle;

  /// Whether the island is shown for this state: every phase but idle.
  bool get isVisible => !isIdle;

  bool get isRecording => phase == MeetingPhase.recording;

  /// The folder the island shows and Record starts with.
  String get shownFolder =>
      folder.isNotEmpty ? folder : (selectedFolder ?? defaultFolder ?? '');

  /// The folder picker works only before the recording starts.
  bool get canChooseFolder => phase == MeetingPhase.detected;

  /// The island's title: "Meeting note taker", then " · Zoom" when the app is
  /// known.
  String get title =>
      app.isEmpty
      ? trs('meeting.state.title', 'Meeting note taker')
      : trs(
          'meeting.state.titleApp',
          'Meeting note taker · {app}',
          args: <String, Object?>{'app': app},
        );

  /// Whether [path] is the folder in use.
  bool isCurrentFolder(String path) => path == shownFolder;
  /// What the saved state says: the file name and where it went.
  String get savedLine {
    if (fileName.isEmpty) {
      return savedLocation.isEmpty
          ? ''
          : trs(
              'meeting.state.savedTo',
              'Saved to {location}',
              args: <String, Object?>{'location': savedLocation},
            );
    }
    return savedLocation.isEmpty
        ? fileName
        : trs(
            'meeting.state.fileIn',
            '{file} in {location}',
            args: <String, Object?>{'file': fileName, 'location': savedLocation},
          );
  }

  /// How long the recording has run at [now]: ticked from [startedAt] when the
  /// engine gave it, else the engine's [elapsedSeconds].
  Duration elapsed(DateTime now) {
    final DateTime? start = startedAt;
    // Paused: the clock stands still at what the engine last said.
    if (start == null || paused) return Duration(seconds: elapsedSeconds);
    final Duration running = now.toUtc().difference(start);
    return running.isNegative ? Duration.zero : running;
  }

  /// The map the island's own engine reads with [tryFromMap]: the same keys as
  /// the frame.
  Map<String, Object?> toMap() => <String, Object?>{
    'state': phase.name,
    'app': app,
    'folder': folder,
    'selected_folder': selectedFolder,
    'default_folder': defaultFolder,
    'folders': <Object?>[for (final MeetingFolder f in folders) f.toMap()],
    'location': temporary ? 'temporary' : 'folder',
    'started_at': startedAt?.toUtc().toIso8601String(),
    'elapsed_seconds': elapsedSeconds,
    'segments': segments,
    'file_name': fileName,
    'saved_location': savedLocation,
    'message': message,
    'records_others': recordsOthers,
    'paused': paused,
    'file_path': filePath,
  };

  @override
  bool operator ==(Object other) =>
      other is MeetingState &&
      other.phase == phase &&
      other.app == app &&
      other.folder == folder &&
      other.selectedFolder == selectedFolder &&
      other.defaultFolder == defaultFolder &&
      listEquals(other.folders, folders) &&
      other.temporary == temporary &&
      other.startedAt == startedAt &&
      other.elapsedSeconds == elapsedSeconds &&
      other.segments == segments &&
      other.fileName == fileName &&
      other.savedLocation == savedLocation &&
      other.message == message &&
      other.recordsOthers == recordsOthers &&
      other.paused == paused &&
      other.filePath == filePath;

  @override
  int get hashCode => Object.hash(
    phase,
    app,
    folder,
    selectedFolder,
    defaultFolder,
    Object.hashAll(folders),
    temporary,
    startedAt,
    elapsedSeconds,
    segments,
    fileName,
    savedLocation,
    message,
    recordsOthers,
    paused,
    filePath,
  );
}

/// "8:42" under an hour, "1:02:03" above.
String formatClock(Duration time) {
  final int seconds = time.inSeconds < 0 ? 0 : time.inSeconds;
  final int hours = seconds ~/ 3600;
  final int minutes = (seconds % 3600) ~/ 60;
  final int rest = seconds % 60;
  final String mm = hours > 0 ? minutes.toString().padLeft(2, '0') : '$minutes';
  final String ss = rest.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}

String _text(Object? value) => value is String ? value.trim() : '';

String? _optionalText(Object? value) {
  final String text = _text(value);
  return text.isEmpty ? null : text;
}

DateTime? _time(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;

int _count(Object? value) {
  if (value is int) return value < 0 ? 0 : value;
  if (value is double && value.isFinite) return value < 0 ? 0 : value.round();
  return 0;
}
