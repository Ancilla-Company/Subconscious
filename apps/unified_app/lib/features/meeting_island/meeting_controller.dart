import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';

import 'meeting_state.dart';

/// Follows the engine's meeting note taker and sends the user's choices back.
///
/// The engine owns the meeting. This keeps the last `meeting.state` it sent:
/// [state] is that state while it is not `idle` and null otherwise, so the
/// island is shown exactly while it is not null. The engine replays the
/// current state when the app connects in the middle of a meeting.
final class MeetingController extends ChangeNotifier {
  MeetingController();

  MeetingState? _state;
  EngineSocket? _socket;
  StreamSubscription<WireFrame>? _subscription;
  bool _disposed = false;
  final StreamController<void> _showRequests =
      StreamController<void>.broadcast(sync: true);

  /// The meeting the island shows (any phase but idle), or null.
  MeetingState? get state => _state;

  /// One event per `meeting.show` frame: the engine asks for the island to be
  /// shown again after the user hid it (the tray menu's "Show meeting recorder
  /// controls"). The island then shows [state], if there is one.
  Stream<void> get showRequests => _showRequests.stream;

  /// Listens to [socket]'s frames. A socket that was attached before is
  /// dropped, and so is the state it reported: the new connection reports its
  /// own.
  void attach(EngineSocket socket) {
    if (identical(_socket, socket)) return;
    unawaited(_subscription?.cancel());
    _socket = socket;
    _subscription = socket.frames.listen(handleFrame, onError: (Object _) {});
    _clear();
  }

  /// Stops listening and forgets the meeting (the connection is gone).
  void detach() {
    unawaited(_subscription?.cancel());
    _subscription = null;
    _socket = null;
    _clear();
  }

  /// The connection dropped but the same socket may come back (it reconnects
  /// in place): the meeting on screen is forgotten, the subscription stays so
  /// the state the engine reports after reconnecting is seen.
  void connectionLost() => _clear();

  /// The reducer: applies one frame. Frames that are not meeting state are
  /// ignored; `idle` removes the island.
  void handleFrame(WireFrame frame) {
    // The engine asks to show the island again: not a state, a request.
    if (frame.type == meetingShowFrame) {
      if (!_disposed) _showRequests.add(null);
      return;
    }
    final MeetingState? next = MeetingState.tryFromFrame(frame);
    if (next == null) return;
    if (next.isIdle) {
      _clear();
      return;
    }
    if (_state == next) return;
    _state = next;
    notifyListeners();
  }

  /// Asks the engine to [action]. [folder] goes with `start` and
  /// `select_folder` (null selects the default). Returns false when no meeting
  /// is shown or there is no connection to send it on, and for a local-only
  /// action (hide, browse).
  bool sendControl(MeetingControlAction action, {String? folder}) {
    // Hide and browse stay in this app: they are never a `meeting.control`.
    if (action.isLocalOnly) return false;
    final EngineSocket? socket = _socket;
    if (_state == null || socket == null || !socket.isConnected) return false;
    try {
      socket.send(
        type: meetingControlFrame,
        data: MeetingControl(action, folder: folder).toMap(),
      );
      return true;
    } on StateError {
      return false;
    }
  }

  void _clear() {
    if (_state == null) return;
    _state = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _socket = null;
    unawaited(_showRequests.close());
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }
}
