import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/meeting_island/meeting_controller.dart';
import 'package:unified_app/features/meeting_island/meeting_state.dart';

/// A `meeting.state` frame as the engine sends it (contracts.md, section 10).
WireFrame stateFrame({String state = 'detected', Map<String, dynamic>? extra}) =>
    WireFrame(
      type: 'meeting.state',
      data: <String, dynamic>{
        'state': state,
        'app': 'Zoom',
        'folder': r'C:\Users\me\Docs\Meetings',
        'selected_folder': null,
        'default_folder': r'C:\Users\me\Docs\Meetings',
        'folders': <Map<String, dynamic>>[
          <String, dynamic>{
            'path': r'C:\Users\me\Docs\Meetings',
            'default': true,
            'temporary': false,
          },
          <String, dynamic>{'path': r'D:\Notes', 'default': false, 'temporary': false},
          <String, dynamic>{'path': '/tmp/meetings', 'default': false, 'temporary': true},
        ],
        'location': 'folder',
        'started_at': null,
        'elapsed_seconds': 0,
        'segments': 0,
        'file_name': null,
        'saved_location': null,
        'message': null,
        'records_others': false,
        ...?extra,
      },
    );
final class _FakeSocket implements EngineSocket {
  final StreamController<WireFrame> controller =
      StreamController<WireFrame>.broadcast(sync: true);
  final List<WireFrame> sent = <WireFrame>[];
  bool connected = true;

  @override
  Stream<WireFrame> get frames => controller.stream;

  @override
  bool get isConnected => connected;

  @override
  String send({required String type, Map<String, dynamic>? data, String? id}) {
    if (!connected) throw StateError('The engine WebSocket is not connected.');
    sent.add(WireFrame(type: type, id: id, data: data));
    return 'f${sent.length}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('meeting.state parsing', () {
    test('reads every field of the contract', () {
      final MeetingState? state = MeetingState.tryFromFrame(
        stateFrame(
          state: 'recording',
          extra: <String, dynamic>{
            'selected_folder': r'D:\Notes',
            'folder': r'D:\Notes',
            'started_at': '2026-12-05T14:30:00Z',
            'elapsed_seconds': 754,
            'segments': 12,
            'file_name': '2026-12-05 14-30 Zoom meeting.md',
            'saved_location': r'D:\Notes',
            'message': 'Only your microphone is recorded.',
            'records_others': true,
          },
        ),
      );
      expect(state, isNotNull);
      expect(state!.phase, MeetingPhase.recording);
      expect(state.isRecording, isTrue);
      expect(state.isVisible, isTrue);
      expect(state.app, 'Zoom');
      expect(state.folder, r'D:\Notes');
      expect(state.selectedFolder, r'D:\Notes');
      expect(state.defaultFolder, r'C:\Users\me\Docs\Meetings');
      expect(state.shownFolder, r'D:\Notes');
      expect(state.folders.map((MeetingFolder f) => f.path), <String>[
        r'C:\Users\me\Docs\Meetings',
        r'D:\Notes',
        '/tmp/meetings',
      ]);
      expect(state.folders.first.isDefault, isTrue);
      expect(state.folders.first.temporary, isFalse);
      expect(state.folders.last.temporary, isTrue);
      expect(state.temporary, isFalse);
      expect(state.startedAt, DateTime.utc(2026, 12, 5, 14, 30));
      expect(state.elapsedSeconds, 754);
      expect(state.segments, 12);
      expect(state.fileName, '2026-12-05 14-30 Zoom meeting.md');
      expect(state.savedLocation, r'D:\Notes');
      expect(state.message, 'Only your microphone is recorded.');
      expect(state.recordsOthers, isTrue);
    });

    test('location temporary is read', () {
      expect(
        MeetingState.tryFromFrame(
          stateFrame(extra: <String, dynamic>{'location': 'temporary'}),
        )!.temporary,
        isTrue,
      );
    });

    test('every phase of the contract is known; idle is not visible', () {
      for (final MapEntry<String, MeetingPhase> entry
          in <String, MeetingPhase>{
            'idle': MeetingPhase.idle,
            'detected': MeetingPhase.detected,
            'recording': MeetingPhase.recording,
            'saving': MeetingPhase.saving,
            'saved': MeetingPhase.saved,
            'error': MeetingPhase.error,
          }.entries) {
        final MeetingState state = MeetingState.tryFromFrame(
          stateFrame(state: entry.key),
        )!;
        expect(state.phase, entry.value, reason: entry.key);
        expect(state.isVisible, entry.value != MeetingPhase.idle);
        expect(state.isIdle, entry.value == MeetingPhase.idle);
      }
    });

    test('the default folder is shown until the user picks one', () {
      final MeetingState state = MeetingState.tryFromFrame(stateFrame())!;
      expect(state.selectedFolder, isNull);
      expect(state.shownFolder, r'C:\Users\me\Docs\Meetings');
      final MeetingState picked = MeetingState.tryFromFrame(
        stateFrame(
          extra: <String, dynamic>{
            'selected_folder': r'D:\Notes',
            'folder': r'D:\Notes',
          },
        ),
      )!;
      expect(picked.shownFolder, r'D:\Notes');
      expect(picked.isCurrentFolder(r'D:\Notes'), isTrue);
      expect(picked.isCurrentFolder(r'C:\Users\me\Docs\Meetings'), isFalse);
      // The default stays known while another folder is picked.
      expect(picked.defaultFolder, r'C:\Users\me\Docs\Meetings');
    });

    test('missing or odd fields fall back to calm defaults', () {
      final MeetingState state = MeetingState.tryFromFrame(
        const WireFrame(
          type: 'meeting.state',
          data: <String, dynamic>{
            'state': 'error',
            'elapsed_seconds': -4,
            'segments': 'many',
            'started_at': 'soon',
            'folders': 'none',
          },
        ),
      )!;
      expect(state.app, '');
      expect(state.folder, '');
      expect(state.shownFolder, '');
      expect(state.selectedFolder, isNull);
      expect(state.defaultFolder, isNull);
      expect(state.folders, isEmpty);
      expect(state.temporary, isFalse);
      expect(state.startedAt, isNull);
      expect(state.elapsedSeconds, 0);
      expect(state.segments, 0);
      expect(state.message, '');
      expect(state.recordsOthers, isFalse);
    });

    test('shownFolder falls back to the selected, then the default folder', () {
      final MeetingState selected = MeetingState.tryFromFrame(
        stateFrame(
          extra: <String, dynamic>{'folder': null, 'selected_folder': '/a'},
        ),
      )!;
      expect(selected.shownFolder, '/a');
      final MeetingState fallback = MeetingState.tryFromFrame(
        stateFrame(extra: <String, dynamic>{'folder': null}),
      )!;
      expect(fallback.shownFolder, r'C:\Users\me\Docs\Meetings');
    });

    test('folders without a path are dropped', () {
      final MeetingState state = MeetingState.tryFromFrame(
        stateFrame(
          extra: <String, dynamic>{
            'folders': <Object?>[
              <String, dynamic>{'path': ''},
              'not a map',
              <String, dynamic>{'path': '/kept'},
            ],
          },
        ),
      )!;
      expect(state.folders.map((MeetingFolder f) => f.path), <String>['/kept']);
    });
    test('frames that are not usable return null', () {
      expect(
        MeetingState.tryFromFrame(
          const WireFrame(type: 'chat.delta', data: <String, dynamic>{}),
        ),
        isNull,
      );
      expect(
        MeetingState.tryFromFrame(const WireFrame(type: 'meeting.state')),
        isNull,
      );
      expect(MeetingState.tryFromFrame(stateFrame(state: 'exploded')), isNull);
      expect(
        MeetingState.tryFromFrame(
          // The old desktop control frames are not meeting frames.
          const WireFrame(
            type: 'desktop.session.state',
            data: <String, dynamic>{'state': 'active'},
          ),
        ),
        isNull,
      );
    });

    test('survives the round trip to the island engine', () {
      final MeetingState state = MeetingState.tryFromFrame(
        stateFrame(
          state: 'recording',
          extra: <String, dynamic>{
            'started_at': '2026-12-05T14:30:00Z',
            'elapsed_seconds': 5,
            'message': 'Only your microphone is recorded.',
            'location': 'temporary',
            'selected_folder': '/x',
          },
        ),
      )!;
      expect(MeetingState.tryFromMap(state.toMap()), state);
      expect(MeetingState.tryFromMap(state.toMap())!.defaultFolder,
          r'C:\Users\me\Docs\Meetings');
      expect(MeetingState.tryFromMap(state.toMap())!.hashCode, state.hashCode);
      expect(MeetingState.tryFromMap('nope'), isNull);
      expect(MeetingState.tryFromMap(<Object?, Object?>{}), isNull);
    });
  });

  group('MeetingState words and numbers', () {
    test('the title is Meeting note taker, with the app when there is one', () {
      expect(
        MeetingState.tryFromFrame(stateFrame())!.title,
        'Meeting note taker · Zoom',
      );
      expect(
        MeetingState.tryFromFrame(
          stateFrame(extra: <String, dynamic>{'app': null}),
        )!.title,
        'Meeting note taker',
      );
    });

    test('splitFolderPath gives the last folder name and the path above', () {
      expect(splitFolderPath(r'C:\Users\me\Docs\Meetings'), (
        name: 'Meetings',
        parent: r'C:\Users\me\Docs',
      ));
      expect(splitFolderPath('/home/me/Meetings/'), (
        name: 'Meetings',
        parent: '/home/me',
      ));
      expect(splitFolderPath(r'D:\Notes'), (name: 'Notes', parent: r'D:\'));
      expect(splitFolderPath('/tmp'), (name: 'tmp', parent: '/'));
      expect(splitFolderPath('Meetings'), (name: 'Meetings', parent: ''));
      expect(splitFolderPath(''), (name: '', parent: ''));
    });

    test('the saved line has the file name and where it is', () {
      MeetingState saved({String? file, String? where}) =>
          MeetingState.tryFromFrame(
            stateFrame(
              state: 'saved',
              extra: <String, dynamic>{
                'file_name': file,
                'saved_location': where,
              },
            ),
          )!;
      expect(
        saved(file: 'a.md', where: r'D:\Notes').savedLine,
        r'a.md in D:\Notes',
      );
      expect(saved(file: 'a.md').savedLine, 'a.md');
      expect(
        saved(where: 'a temporary folder').savedLine,
        'Saved to a temporary folder',
      );
      expect(saved().savedLine, '');
    });
    test('the clock runs from started_at, else from the snapshot', () {
      final MeetingState running = MeetingState.tryFromFrame(
        stateFrame(
          state: 'recording',
          extra: <String, dynamic>{
            'started_at': '2026-12-05T14:30:00Z',
            'elapsed_seconds': 1,
          },
        ),
      )!;
      expect(
        running.elapsed(DateTime.utc(2026, 12, 5, 14, 42, 34)),
        const Duration(minutes: 12, seconds: 34),
      );
      // A clock slightly behind the engine's never goes negative.
      expect(running.elapsed(DateTime.utc(2026, 12, 5, 14, 29)), Duration.zero);
      final MeetingState snapshot = MeetingState.tryFromFrame(
        stateFrame(
          state: 'recording',
          extra: <String, dynamic>{'elapsed_seconds': 754},
        ),
      )!;
      expect(snapshot.elapsed(DateTime.utc(2030)), const Duration(seconds: 754));
    });

    test('formatClock: minutes and seconds, hours when needed', () {
      expect(formatClock(const Duration(seconds: 5)), '0:05');
      expect(formatClock(const Duration(minutes: 12, seconds: 34)), '12:34');
      expect(
        formatClock(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
      expect(formatClock(const Duration(seconds: -3)), '0:00');
    });

    test('the picker is for the detected state only', () {
      expect(MeetingState.tryFromFrame(stateFrame())!.canChooseFolder, isTrue);
      for (final String phase in <String>['recording', 'saving', 'saved', 'error']) {
        expect(
          MeetingState.tryFromFrame(stateFrame(state: phase))!.canChooseFolder,
          isFalse,
          reason: phase,
        );
      }
    });
  });

  group('MeetingControl', () {
    test('has the wire values of the contract', () {
      expect(
        MeetingControlAction.values.map((MeetingControlAction a) => a.wire),
        <String>['start', 'stop', 'dismiss', 'select_folder', 'hide', 'browse'],
      );
      expect(
        const MeetingControl(
          MeetingControlAction.selectFolder,
          folder: r'D:\Notes',
        ).toMap(),
        <String, Object?>{'action': 'select_folder', 'folder': r'D:\Notes'},
      );
      // null selects the default folder: the key is there with a null value.
      expect(
        const MeetingControl(MeetingControlAction.selectFolder).toMap(),
        <String, Object?>{'action': 'select_folder', 'folder': null},
      );
      expect(
        const MeetingControl(MeetingControlAction.start).toMap(),
        <String, Object?>{'action': 'start'},
      );
      expect(
        const MeetingControl(MeetingControlAction.stop).toMap(),
        <String, Object?>{'action': 'stop'},
      );
    });

    test('reads back what it wrote and ignores anything else', () {
      const MeetingControl start = MeetingControl(
        MeetingControlAction.start,
        folder: '/notes',
      );
      expect(MeetingControl.tryFromMap(start.toMap()), start);
      expect(
        MeetingControl.tryFromMap(<Object?, Object?>{'action': 'dismiss'}),
        const MeetingControl(MeetingControlAction.dismiss),
      );
      expect(
        MeetingControl.tryFromMap(<Object?, Object?>{'action': 'pause'}),
        isNull,
      );
      expect(
        MeetingControl.tryFromMap(<Object?, Object?>{
          'action': 'select_workspace',
        }),
        isNull,
      );
      expect(MeetingControl.tryFromMap('stop'), isNull);
    });

    test('hide and browse are local to the app, the others go to the engine',
        () {
      const Set<MeetingControlAction> local = <MeetingControlAction>{
        MeetingControlAction.hide,
        MeetingControlAction.browse,
      };
      for (final MeetingControlAction action in MeetingControlAction.values) {
        expect(action.isLocalOnly, local.contains(action), reason: action.name);
      }
      expect(
        MeetingControl.tryFromMap(<Object?, Object?>{'action': 'hide'}),
        const MeetingControl(MeetingControlAction.hide),
      );
      expect(
        MeetingControl.tryFromMap(<Object?, Object?>{'action': 'browse'}),
        const MeetingControl(MeetingControlAction.browse),
      );
    });
  });
  group('MeetingController', () {
    late _FakeSocket socket;
    late MeetingController controller;
    int notifications = 0;

    setUp(() {
      socket = _FakeSocket();
      controller = MeetingController()..attach(socket);
      notifications = 0;
      controller.addListener(() => notifications++);
    });

    tearDown(() => controller.dispose());

    test('follows the phases and hides on idle', () {
      expect(controller.state, isNull);
      socket.controller.add(stateFrame());
      expect(controller.state?.phase, MeetingPhase.detected);
      socket.controller.add(stateFrame(state: 'recording'));
      expect(controller.state?.phase, MeetingPhase.recording);
      socket.controller.add(stateFrame(state: 'saving'));
      expect(controller.state?.phase, MeetingPhase.saving);
      socket.controller.add(stateFrame(state: 'saved'));
      expect(controller.state?.phase, MeetingPhase.saved);
      socket.controller.add(stateFrame(state: 'error'));
      expect(controller.state?.phase, MeetingPhase.error);
      socket.controller.add(stateFrame(state: 'idle'));
      expect(controller.state, isNull);
    });

    test('an identical frame does not notify again', () {
      socket.controller.add(stateFrame());
      socket.controller.add(stateFrame());
      expect(notifications, 1);
      socket.controller.add(
        stateFrame(extra: <String, dynamic>{'selected_folder': '/b'}),
      );
      expect(notifications, 2);
      expect(controller.state?.selectedFolder, '/b');
    });

    test('ignores frames of other types and unusable frames', () {
      socket.controller.add(
        const WireFrame(type: 'chat.delta', data: <String, dynamic>{}),
      );
      socket.controller.add(stateFrame(state: 'exploded'));
      socket.controller.add(
        const WireFrame(
          type: 'desktop.session.state',
          data: <String, dynamic>{'session_id': 'abc', 'state': 'active'},
        ),
      );
      expect(controller.state, isNull);
      expect(notifications, 0);
    });

    test('an idle frame with nothing shown changes nothing', () {
      socket.controller.add(stateFrame(state: 'idle'));
      expect(controller.state, isNull);
      expect(notifications, 0);
    });

    test('sends start, stop, dismiss and select_folder', () {
      socket.controller.add(stateFrame());
      expect(
        controller.sendControl(MeetingControlAction.selectFolder, folder: '/b'),
        isTrue,
      );
      expect(
        controller.sendControl(MeetingControlAction.selectFolder),
        isTrue,
      );
      expect(
        controller.sendControl(MeetingControlAction.start, folder: '/b'),
        isTrue,
      );
      expect(controller.sendControl(MeetingControlAction.stop), isTrue);
      expect(controller.sendControl(MeetingControlAction.dismiss), isTrue);
      expect(socket.sent.map((WireFrame f) => f.type).toSet(), <String>{
        'meeting.control',
      });
      expect(
        socket.sent.map((WireFrame f) => f.data),
        <Map<String, dynamic>>[
          <String, dynamic>{'action': 'select_folder', 'folder': '/b'},
          <String, dynamic>{'action': 'select_folder', 'folder': null},
          <String, dynamic>{'action': 'start', 'folder': '/b'},
          <String, dynamic>{'action': 'stop'},
          <String, dynamic>{'action': 'dismiss'},
        ],
      );
      // The wire frame is the envelope of the contract.
      expect(
        socket.sent.first.toJson(),
        containsPair('type', 'meeting.control'),
      );
      // Nothing is changed locally: the island follows the engine.
      expect(controller.state?.phase, MeetingPhase.detected);
    });

    test('hide and browse are never sent to the engine', () {
      socket.controller.add(stateFrame(state: 'recording'));
      expect(controller.sendControl(MeetingControlAction.hide), isFalse);
      expect(controller.sendControl(MeetingControlAction.browse), isFalse);
      expect(socket.sent, isEmpty);
    });
    test('meeting.show is a request to show, not a state', () {
      final List<int> requests = <int>[];
      final StreamSubscription<void> subscription = controller.showRequests
          .listen((_) => requests.add(requests.length));
      addTearDown(subscription.cancel);
      socket.controller.add(stateFrame(state: 'recording'));
      notifications = 0;
      socket.controller.add(const WireFrame(type: 'meeting.show'));
      socket.controller.add(
        const WireFrame(type: 'meeting.show', data: <String, dynamic>{}),
      );
      expect(requests, hasLength(2));
      // The state is what the engine last said: show changes nothing in it.
      expect(controller.state?.phase, MeetingPhase.recording);
      expect(notifications, 0);
    });

    test('meeting.show with no meeting shows nothing', () {
      int requests = 0;
      final StreamSubscription<void> subscription = controller.showRequests
          .listen((_) => requests++);
      addTearDown(subscription.cancel);
      socket.controller.add(const WireFrame(type: 'meeting.show'));
      expect(requests, 1);
      expect(controller.state, isNull);
    });

    test('cannot send without a meeting on screen or a connection', () {
      expect(controller.sendControl(MeetingControlAction.stop), isFalse);
      socket.controller.add(stateFrame(state: 'recording'));
      socket.connected = false;
      expect(controller.sendControl(MeetingControlAction.stop), isFalse);
      expect(socket.sent, isEmpty);
    });

    test('a new socket drops the old state and stops listening to the old', () {
      socket.controller.add(stateFrame());
      final _FakeSocket next = _FakeSocket();
      controller.attach(next);
      expect(controller.state, isNull);
      socket.controller.add(stateFrame(extra: <String, dynamic>{'app': 'Old'}));
      expect(controller.state, isNull);
      next.controller.add(stateFrame(extra: <String, dynamic>{'app': 'Fresh'}));
      expect(controller.state?.app, 'Fresh');
      // Attaching the same socket again keeps what is shown.
      controller.attach(next);
      expect(controller.state?.app, 'Fresh');
    });

    test('a replayed state after connecting shows the island', () {
      // The engine replays the current state when the app connects mid-meeting.
      final _FakeSocket next = _FakeSocket();
      controller.attach(next);
      next.controller.add(stateFrame(state: 'recording'));
      expect(controller.state?.phase, MeetingPhase.recording);
    });

    test('detach forgets the meeting', () {
      socket.controller.add(stateFrame());
      controller.detach();
      expect(controller.state, isNull);
      expect(controller.sendControl(MeetingControlAction.stop), isFalse);
    });

    test('a lost connection clears the meeting but keeps listening', () {
      socket.controller.add(stateFrame(state: 'recording'));
      expect(controller.state, isNotNull);
      socket.connected = false;
      controller.connectionLost();
      expect(controller.state, isNull);
      expect(controller.sendControl(MeetingControlAction.stop), isFalse);
      // The same socket reconnects in place; what the engine reports next shows.
      socket.connected = true;
      socket.controller.add(stateFrame(extra: <String, dynamic>{'app': 'Meet'}));
      expect(controller.state?.app, 'Meet');
      expect(controller.sendControl(MeetingControlAction.stop), isTrue);
    });
  });
}
