import 'dart:async';
import 'dart:io' show Directory;

import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:flutter/foundation.dart';

import 'island_placement.dart';
import 'island_platform.dart';
import 'meeting_controller.dart';
import 'meeting_state.dart';

/// Shows the island while the meeting note taker is not idle, and carries the
/// user's Record / Stop / Dismiss / Hide / folder choice and the island's
/// position between the island's window and the rest of the app.
///
/// It reads [MeetingController.state]: not null means the window is open,
/// null means it is closed (its engine is freed), unless the user hid it.
///
/// Hide closes the window while the recording carries on; the controller then
/// remembers [isHidden]. It stays hidden until a meeting is detected or a
/// recording starts (the phase becomes detected or recording from another one),
/// or until the engine sends `meeting.show`. Hide never reaches the engine.
final class MeetingIslandController implements IslandEvents {
  MeetingIslandController({
    required this.meeting,
    required this.platform,
    required this.store,
    required this.look,
    this.onError,
    this.pickFolder = pickMeetingFolder,
  }) {
    platform.events = this;
    _lastPhase = meeting.state?.phase;
    meeting.addListener(_onMeetingChanged);
    _showSubscription = meeting.showRequests.listen((_) => show());
  }

  final MeetingController meeting;
  final IslandPlatform platform;
  final IslandPlacementStore store;

  /// The app's look (theme) for the island.
  final IslandLook Function() look;

  /// Told about a window that could not be opened, updated or saved.
  final void Function(Object error, StackTrace stack)? onError;

  /// Opens the system folder dialog (in this, the main engine) and returns the
  /// folder chosen, or null. [initialDirectory] is the folder in use when it
  /// exists. Tests pass their own.
  final Future<String?> Function(String? initialDirectory) pickFolder;

  bool _shown = false;
  bool _hidden = false;
  MeetingPhase? _lastPhase;
  StreamSubscription<void>? _showSubscription;
  bool _disposed = false;
  bool _running = false;
  bool _again = false;
  IslandPlacement? _placement;
  MeetingState? _sentState;
  IslandLook? _sentLook;
  Future<void> _idle = Future<void>.value();

  /// True while the island's window is open.
  bool get isShown => _shown;

  /// True while the user has hidden the island (the window is closed and the
  /// meeting goes on).
  bool get isHidden => _hidden;

  /// Completes when every requested show, update and hide has been applied.
  @visibleForTesting
  Future<void> get settled async {
    Future<void> last;
    do {
      last = _idle;
      await last;
    } while (!identical(last, _idle));
  }

  void _onMeetingChanged() {
    final MeetingPhase? phase = meeting.state?.phase;
    final MeetingPhase? previous = _lastPhase;
    _lastPhase = phase;
    // A new meeting is detected or a recording starts: whatever the user hid
    // before, this is news they need to see.
    if (phase != previous &&
        (phase == MeetingPhase.detected || phase == MeetingPhase.recording)) {
      _hidden = false;
    }
    sync();
  }

  /// Shows the island again after it was hidden (`meeting.show`), with the
  /// latest meeting state. Nothing happens while there is no meeting.
  void show() {
    if (_disposed) return;
    _hidden = false;
    sync();
  }

  /// Brings the window in line with the meeting. Calls that arrive while one
  /// is running are folded into one more pass, so show/update/hide never
  /// overlap.
  void sync() {
    if (_disposed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _idle = _drain();
  }

  Future<void> _drain() async {
    try {
      do {
        _again = false;
        await _apply();
      } while (_again && !_disposed);
    } finally {
      _running = false;
    }
  }

  Future<void> _apply() async {
    final MeetingState? state = _hidden ? null : meeting.state;
    try {
      if (state == null) {
        if (_shown) {
          _shown = false;
          _sentState = null;
          await platform.hide();
        }
        return;
      }
      if (!_shown) {
        _shown = true;
        _placement ??= store.load();
        final IslandLook current = look();
        _sentState = state;
        _sentLook = current;
        try {
          await platform.show(
            meeting: state,
            placement: _placement!,
            look: current,
          );
        } on Object {
          // Not open: the next change of the meeting tries again.
          _shown = false;
          _sentState = null;
          rethrow;
        }
        return;
      }
      final IslandLook current = look();
      if (state == _sentState && current == _sentLook) return;
      _sentState = state;
      _sentLook = current;
      await platform.update(meeting: state, look: current);
    } on Object catch (error, stack) {
      onError?.call(error, stack);
    }
  }

  /// Pushes the app's look (theme) to the open window.
  void refreshLook() => sync();

  @override
  void onControl(MeetingControl control) {
    if (control.action == MeetingControlAction.hide) {
      // Local only: close the window and keep the recording going. There is
      // nothing to hide when no meeting is on.
      if (meeting.state != null) {
        _hidden = true;
        sync();
      }
      return;
    }
    if (control.action == MeetingControlAction.browse) {
      unawaited(_browse());
      return;
    }
    meeting.sendControl(control.action, folder: control.folder);
  }

  /// The browse action: the system folder dialog, then select_folder.
  /// The dialog is opened here, in the main engine, not in the island's.
  Future<void> _browse() async {
    try {
      final String current = meeting.state?.shownFolder ?? '';
      final String? initial = current.isNotEmpty && _exists(current)
          ? current
          : null;
      final String? chosen = await pickFolder(initial);
      if (_disposed || chosen == null || chosen.isEmpty) return;
      meeting.sendControl(MeetingControlAction.selectFolder, folder: chosen);
    } on Object catch (error, stack) {
      onError?.call(error, stack);
    }
  }

  static bool _exists(String path) {
    try {
      return Directory(path).existsSync();
    } on Object {
      return false;
    }
  }

  @override
  void onPlacement(IslandPlacement placement) {
    final IslandPlacement merged = IslandPlacement(
      x: placement.x ?? _placement?.x,
      y: placement.y ?? _placement?.y,
    );
    if (merged == _placement) return;
    _placement = merged;
    unawaited(
      store.save(merged).catchError((Object error, StackTrace stack) {
        onError?.call(error, stack);
      }),
    );
  }

  void dispose() {
    _disposed = true;
    meeting.removeListener(_onMeetingChanged);
    unawaited(_showSubscription?.cancel());
    _showSubscription = null;
    platform.events = null;
    if (_shown) {
      _shown = false;
      unawaited(platform.hide().catchError((Object _) {}));
    }
  }
}

/// The system folder dialog (file_selector), starting in [initialDirectory].
Future<String?> pickMeetingFolder(String? initialDirectory) =>
    file_selector.getDirectoryPath(initialDirectory: initialDirectory);
