import 'dart:async';
import 'dart:io';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/meeting_island/island_placement.dart';
import 'package:unified_app/features/meeting_island/island_platform.dart';
import 'package:unified_app/features/meeting_island/meeting_controller.dart';
import 'package:unified_app/features/meeting_island/meeting_island_controller.dart';
import 'package:unified_app/features/meeting_island/meeting_state.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';

final class _FakeSocket implements EngineSocket {
  final StreamController<WireFrame> controller =
      StreamController<WireFrame>.broadcast(sync: true);
  final List<WireFrame> sent = <WireFrame>[];

  @override
  Stream<WireFrame> get frames => controller.stream;

  @override
  bool get isConnected => true;

  @override
  String send({required String type, Map<String, dynamic>? data, String? id}) {
    sent.add(WireFrame(type: type, id: id, data: data));
    return 'f${sent.length}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WireFrame _frame(String state, {String app = 'Zoom', String? selected}) =>
    WireFrame(
      type: 'meeting.state',
      data: <String, dynamic>{
        'state': state,
        'app': app,
        'folder': selected ?? '/docs/Meetings',
        'selected_folder': selected,
        'default_folder': '/docs/Meetings',
        'folders': <Map<String, dynamic>>[
          <String, dynamic>{
            'path': '/docs/Meetings',
            'default': true,
            'temporary': false,
          },
          <String, dynamic>{
            'path': '/notes',
            'default': false,
            'temporary': false,
          },
        ],
        'location': 'folder',
      },
    );
final class _FakePlatform implements IslandPlatform {
  final List<String> calls = <String>[];
  IslandPlacement? shownAt;
  MeetingState? lastState;
  Object? showError;
  IslandEvents? _events;
  Completer<void>? gate;

  @override
  set events(IslandEvents? value) => _events = value;

  IslandEvents get events => _events!;

  @override
  Future<IslandCapabilities> capabilities() async =>
      const IslandCapabilities(available: true);

  @override
  Future<void> show({
    required MeetingState meeting,
    required IslandPlacement placement,
    required IslandLook look,
  }) async {
    calls.add('show');
    if (showError != null) throw showError!;
    await gate?.future;
    shownAt = placement;
    lastState = meeting;
  }

  @override
  Future<void> update({
    required MeetingState meeting,
    required IslandLook look,
  }) async {
    calls.add('update');
    lastState = meeting;
  }

  @override
  Future<void> hide() async => calls.add('hide');
}

final class _MemoryStore implements IslandPlacementStore {
  _MemoryStore([this.value = const IslandPlacement()]);

  IslandPlacement value;
  final List<IslandPlacement> saved = <IslandPlacement>[];

  @override
  IslandPlacement load() => value;

  @override
  Future<void> save(IslandPlacement placement) async {
    saved.add(placement);
    value = placement;
  }
}

const IslandLook _look = IslandLook(seedColor: Color(0xFF0067C0), dark: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('IslandPlacement', () {
    test('round-trips through its settings value', () {
      const IslandPlacement placement = IslandPlacement(x: 120.4, y: -30);
      // The last field is the old collapsed flag, always written as 0.
      expect(placement.encode(), '120,-30,0');
      final IslandPlacement back = IslandPlacement.parse(placement.encode());
      expect(back.x, 120);
      expect(back.y, -30);
      expect(back.hasPosition, isTrue);
    });

    test('a never-moved island has no position', () {
      const IslandPlacement placement = IslandPlacement();
      expect(placement.encode(), ',,0');
      expect(IslandPlacement.parse(',,0').hasPosition, isFalse);
      expect(placement.toMap(), <String, Object?>{});
    });

    test('a value saved by the collapsible island still reads', () {
      // Version one wrote x,y,collapsed. The position is kept, the flag is
      // ignored: there is no collapsed island any more.
      final IslandPlacement placement = IslandPlacement.parse('640,48,1');
      expect(placement.x, 640);
      expect(placement.y, 48);
      expect(placement.encode(), '640,48,0');
      expect(placement.toMap(), <String, Object?>{'x': 640.0, 'y': 48.0});
      expect(IslandPlacement.parse(',,1').hasPosition, isFalse);
    });

    test('garbage reads as the default', () {
      for (final String? value in <String?>[null, '', 'x', '1,2', 'a,b,c,d']) {
        final IslandPlacement placement = IslandPlacement.parse(value);
        expect(placement.hasPosition, isFalse, reason: '');
      }
      expect(IslandPlacement.parse('NaN,5,0').hasPosition, isFalse);
    });
  });
  group('SettingsIslandPlacementStore', () {
    test('saves into the per-client settings and reads it back', () async {
      final DashboardSettingsController settings = DashboardSettingsController(
        repositoryProvider: () => null,
      );
      final SettingsIslandPlacementStore store = SettingsIslandPlacementStore(
        settings,
      );
      expect(store.load().hasPosition, isFalse);
      // With no engine the settings keep the value locally (and send it once
      // the engine is back), which is also what survives a reconnect.
      await store.save(const IslandPlacement(x: 40, y: 12));
      expect(
        settings.generalSettings[SettingsIslandPlacementStore.key],
        '40,12,0',
      );
      final IslandPlacement back = store.load();
      expect(back.x, 40);
      expect(back.y, 12);
    });
  });

  group('MeetingIslandController', () {
    late _FakeSocket socket;
    late MeetingController meeting;
    late _FakePlatform platform;
    late _MemoryStore store;
    late MeetingIslandController island;
    final List<Object> errors = <Object>[];

    setUp(() {
      errors.clear();
      socket = _FakeSocket();
      meeting = MeetingController()..attach(socket);
      platform = _FakePlatform();
      store = _MemoryStore(const IslandPlacement(x: 300, y: 20));
      island = MeetingIslandController(
        meeting: meeting,
        platform: platform,
        store: store,
        look: () => _look,
        onError: (Object error, StackTrace stack) => errors.add(error),
      );
    });

    tearDown(() {
      island.dispose();
      meeting.dispose();
    });

    test('opens on detected, updates on change, closes on idle', () async {
      expect(island.isShown, isFalse);
      socket.controller.add(_frame('detected'));
      await island.settled;
      expect(platform.calls, <String>['show']);
      expect(platform.shownAt?.x, 300);
      expect(platform.lastState?.phase, MeetingPhase.detected);
      expect(island.isShown, isTrue);

      socket.controller.add(_frame('recording'));
      await island.settled;
      expect(platform.calls, <String>['show', 'update']);
      expect(platform.lastState?.phase, MeetingPhase.recording);

      socket.controller.add(_frame('saving'));
      socket.controller.add(_frame('saved'));
      await island.settled;
      expect(platform.lastState?.phase, MeetingPhase.saved);

      socket.controller.add(_frame('idle'));
      await island.settled;
      expect(platform.calls.last, 'hide');
      expect(island.isShown, isFalse);
    });

    test('every phase but idle shows the island', () async {
      for (final String phase in <String>[
        'detected',
        'recording',
        'saving',
        'saved',
        'error',
      ]) {
        final _FakePlatform other = _FakePlatform();
        final MeetingController follower = MeetingController()
          ..attach(socket);
        final MeetingIslandController shown = MeetingIslandController(
          meeting: follower,
          platform: other,
          store: _MemoryStore(),
          look: () => _look,
        );
        socket.controller.add(_frame(phase));
        await shown.settled;
        expect(shown.isShown, isTrue, reason: phase);
        expect(other.calls.first, 'show', reason: phase);
        shown.dispose();
        follower.dispose();
      }
    });

    test('a meeting that is already recording shows on connect', () async {
      // The engine replays the state to a client that connects mid-meeting.
      final _FakeSocket reconnected = _FakeSocket();
      meeting.attach(reconnected);
      reconnected.controller.add(_frame('recording'));
      await island.settled;
      expect(island.isShown, isTrue);
      expect(platform.lastState?.phase, MeetingPhase.recording);
    });

    test('nothing is shown for a stream with no meeting', () async {
      socket.controller.add(_frame('idle'));
      await island.settled;
      expect(platform.calls, isEmpty);
    });

    test('losing the connection closes the island', () async {
      socket.controller.add(_frame('recording'));
      await island.settled;
      meeting.connectionLost();
      await island.settled;
      expect(platform.calls, <String>['show', 'hide']);
      expect(island.isShown, isFalse);
    });

    test('changes during a slow show are folded into one update', () async {
      platform.gate = Completer<void>();
      socket.controller.add(_frame('detected', app: 'one'));
      socket.controller.add(_frame('detected', app: 'two'));
      socket.controller.add(_frame('detected', app: 'three'));
      platform.gate!.complete();
      await island.settled;
      expect(platform.calls, <String>['show', 'update']);
      expect(platform.lastState?.app, 'three');
    });

    test('an idle during a slow show closes it afterwards', () async {
      platform.gate = Completer<void>();
      socket.controller.add(_frame('detected'));
      socket.controller.add(_frame('idle'));
      platform.gate!.complete();
      await island.settled;
      expect(platform.calls, <String>['show', 'hide']);
      expect(island.isShown, isFalse);
    });

    test('a window that failed to open is tried again on the next change',
        () async {
      platform.showError = PlatformException(code: 'island_failed');
      socket.controller.add(_frame('detected', app: 'one'));
      await island.settled;
      expect(errors, hasLength(1));
      expect(island.isShown, isFalse);
      platform.showError = null;
      socket.controller.add(_frame('detected', app: 'two'));
      await island.settled;
      expect(island.isShown, isTrue);
      expect(platform.calls, <String>['show', 'show']);
    });

    test('a look change with no state change updates nothing', () async {
      socket.controller.add(_frame('detected'));
      await island.settled;
      island.refreshLook();
      await island.settled;
      // Same state, same look: nothing to send.
      expect(platform.calls, <String>['show']);
    });

    test('the buttons of the island become meeting.control frames', () async {
      socket.controller.add(_frame('detected'));
      await island.settled;
      platform.events.onControl(
        const MeetingControl(MeetingControlAction.selectFolder, folder: '/notes'),
      );
      platform.events.onControl(
        const MeetingControl(MeetingControlAction.start, folder: '/notes'),
      );
      platform.events.onControl(const MeetingControl(MeetingControlAction.stop));
      platform.events.onControl(
        const MeetingControl(MeetingControlAction.dismiss),
      );
      expect(
        socket.sent.map((WireFrame f) => '${f.type}:${f.data}'),
        <String>[
          'meeting.control:{action: select_folder, folder: /notes}',
          'meeting.control:{action: start, folder: /notes}',
          'meeting.control:{action: stop}',
          'meeting.control:{action: dismiss}',
        ],
      );
      // The engine decides: the island stays until it reports the new state.
      expect(island.isShown, isTrue);
      expect(platform.lastState?.phase, MeetingPhase.detected);
    });

    group('browse', () {
      test('opens the folder dialog in the current folder and sends '
          'select_folder with the choice, and nothing else', () async {
        final List<String?> asked = <String?>[];
        final MeetingIslandController browsing = MeetingIslandController(
          meeting: meeting,
          platform: _FakePlatform(),
          store: _MemoryStore(),
          look: () => _look,
          pickFolder: (String? initial) async {
            asked.add(initial);
            return '/picked';
          },
        );
        addTearDown(browsing.dispose);
        socket.controller.add(_frame('detected'));
        await browsing.settled;
        browsing.onControl(const MeetingControl(MeetingControlAction.browse));
        await Future<void>.delayed(Duration.zero);
        // '/docs/Meetings' does not exist here, so no starting folder.
        expect(asked, <String?>[null]);
        expect(
          socket.sent.map((WireFrame f) => '${f.type}:${f.data}'),
          <String>['meeting.control:{action: select_folder, folder: /picked}'],
        );
      });

      test('starts in the current folder when it exists', () async {
        final Directory dir = Directory.systemTemp.createTempSync('island');
        addTearDown(() => dir.deleteSync(recursive: true));
        final List<String?> asked = <String?>[];
        final MeetingIslandController browsing = MeetingIslandController(
          meeting: meeting,
          platform: _FakePlatform(),
          store: _MemoryStore(),
          look: () => _look,
          pickFolder: (String? initial) async {
            asked.add(initial);
            return null;
          },
        );
        addTearDown(browsing.dispose);
        socket.controller.add(_frame('detected', selected: dir.path));
        await browsing.settled;
        browsing.onControl(const MeetingControl(MeetingControlAction.browse));
        await Future<void>.delayed(Duration.zero);
        expect(asked, <String?>[dir.path]);
        // The dialog was cancelled: nothing is sent.
        expect(socket.sent, isEmpty);
      });

      test('a failing dialog is reported and sends nothing', () async {
        final MeetingIslandController browsing = MeetingIslandController(
          meeting: meeting,
          platform: _FakePlatform(),
          store: _MemoryStore(),
          look: () => _look,
          onError: (Object error, StackTrace stack) => errors.add(error),
          pickFolder: (String? initial) async => throw StateError('no dialog'),
        );
        addTearDown(browsing.dispose);
        socket.controller.add(_frame('detected'));
        await browsing.settled;
        browsing.onControl(const MeetingControl(MeetingControlAction.browse));
        await Future<void>.delayed(Duration.zero);
        expect(errors, hasLength(1));
        expect(socket.sent, isEmpty);
      });
    });
    test('a moved island is saved and used next time', () async {
      socket.controller.add(_frame('recording'));
      await island.settled;
      platform.events.onPlacement(const IslandPlacement(x: 640, y: 48));
      // An identical report saves nothing.
      platform.events.onPlacement(const IslandPlacement(x: 640, y: 48));
      expect(store.saved.map((IslandPlacement p) => p.encode()), <String>[
        '640,48,0',
      ]);

      socket.controller.add(_frame('idle'));
      await island.settled;
      socket.controller.add(_frame('detected', app: 'Teams'));
      await island.settled;
      expect(platform.shownAt?.x, 640);
    });

    test('a report without a position keeps the last position', () async {
      socket.controller.add(_frame('recording'));
      await island.settled;
      platform.events.onPlacement(const IslandPlacement());
      expect(store.saved, isEmpty);
      expect(store.value.encode(), '300,20,0');
    });

    group('hide', () {
      test('Hide closes the window, the recording carries on, and nothing '
          'goes to the engine', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        expect(island.isShown, isTrue);
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        expect(island.isHidden, isTrue);
        expect(island.isShown, isFalse);
        expect(platform.calls, <String>['show', 'hide']);
        expect(socket.sent, isEmpty);
        // The meeting itself is untouched.
        expect(meeting.state?.phase, MeetingPhase.recording);
      });

      test('a later state of the same recording does not bring it back',
          () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        // A new frame of the recording (the engine sends one on every change).
        socket.controller.add(_frame('recording', selected: '/notes'));
        await island.settled;
        expect(island.isShown, isFalse);
        // Saving and saved do not bring it back either.
        socket.controller.add(_frame('saving'));
        socket.controller.add(_frame('saved'));
        await island.settled;
        expect(island.isShown, isFalse);
        expect(platform.calls, <String>['show', 'hide']);
      });

      test('a new meeting that is detected shows it again', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        socket.controller.add(_frame('saved'));
        socket.controller.add(_frame('idle'));
        await island.settled;
        expect(island.isHidden, isTrue);
        socket.controller.add(_frame('detected', app: 'Teams'));
        await island.settled;
        expect(island.isHidden, isFalse);
        expect(island.isShown, isTrue);
        expect(platform.lastState?.app, 'Teams');
      });

      test('a recording that starts shows it again', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        // A recording that the engine starts by itself (auto start).
        socket.controller.add(_frame('idle'));
        socket.controller.add(_frame('recording', app: 'Meet'));
        await island.settled;
        expect(island.isShown, isTrue);
        expect(platform.lastState?.app, 'Meet');
      });

      test('a connection that comes back mid-recording shows it again',
          () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        meeting.connectionLost();
        socket.controller.add(_frame('recording'));
        await island.settled;
        expect(island.isShown, isTrue);
      });

      test('meeting.show shows it again with the latest state', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        socket.controller.add(_frame('recording', selected: '/notes'));
        await island.settled;
        expect(island.isShown, isFalse);

        socket.controller.add(const WireFrame(type: 'meeting.show'));
        await island.settled;
        expect(island.isHidden, isFalse);
        expect(island.isShown, isTrue);
        expect(platform.calls, <String>['show', 'hide', 'show']);
        expect(platform.lastState?.selectedFolder, '/notes');
        expect(socket.sent, isEmpty);
      });

      test('meeting.show with no meeting opens nothing', () async {
        socket.controller.add(const WireFrame(type: 'meeting.show'));
        await island.settled;
        expect(island.isShown, isFalse);
        expect(platform.calls, isEmpty);
      });

      test('meeting.show while shown changes nothing', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        socket.controller.add(const WireFrame(type: 'meeting.show'));
        await island.settled;
        expect(platform.calls, <String>['show']);
      });

      test('Hide with no meeting does nothing, and the next one is shown',
          () async {
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        expect(island.isHidden, isFalse);
        socket.controller.add(_frame('detected'));
        await island.settled;
        expect(island.isShown, isTrue);
      });

      test('a look change while hidden opens nothing', () async {
        socket.controller.add(_frame('recording'));
        await island.settled;
        platform.events.onControl(
          const MeetingControl(MeetingControlAction.hide),
        );
        await island.settled;
        island.refreshLook();
        await island.settled;
        expect(platform.calls, <String>['show', 'hide']);
      });
    });
    test('dispose closes the window and stops listening', () async {
      socket.controller.add(_frame('recording'));
      await island.settled;
      island.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(platform.calls.last, 'hide');
      socket.controller.add(_frame('detected', app: 'later'));
      await Future<void>.delayed(Duration.zero);
      expect(platform.calls.where((String c) => c == 'show'), hasLength(1));
    });
  });

  group('MethodChannelIslandPlatform', () {
    const MethodChannel channel = MethodChannel('test/island_host');
    final List<MethodCall> calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            if (call.method == 'capabilities') {
              return <String, Object?>{
                'available': true,
                'hiddenFromCapture': true,
              };
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('sends the state, placement and look to the runner', () async {
      final MethodChannelIslandPlatform platform = MethodChannelIslandPlatform(
        channel,
      );
      final MeetingState state = MeetingState.tryFromFrame(
        _frame('detected', app: 'Zoom'),
      )!;
      await platform.show(
        meeting: state,
        placement: const IslandPlacement(x: 5, y: 6),
        look: _look,
      );
      await platform.update(meeting: state, look: _look);
      await platform.hide();
      expect(calls.map((MethodCall c) => c.method), <String>[
        'show',
        'update',
        'hide',
      ]);
      final Map<Object?, Object?> shown =
          calls.first.arguments as Map<Object?, Object?>;
      expect(shown['placement'], <String, Object?>{
        'x': 5.0,
        'y': 6.0,
      });
      final Map<Object?, Object?> sentState =
          shown['state']! as Map<Object?, Object?>;
      expect(sentState['state'], 'detected');
      expect(sentState['app'], 'Zoom');
      expect(MeetingState.tryFromMap(sentState), state);
      expect(IslandLook.tryFromMap(shown['look']), _look);
      final IslandCapabilities capabilities = await platform.capabilities();
      expect(capabilities.available, isTrue);
      expect(capabilities.hiddenFromCapture, isTrue);
    });

    test('control and placement events from the runner reach the app',
        () async {
      final MethodChannelIslandPlatform platform = MethodChannelIslandPlatform(
        channel,
      );
      final List<String> seen = <String>[];
      platform.events = _Events(seen);
      Future<void> fromRunner(String method, Object? arguments) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              channel.name,
              channel.codec.encodeMethodCall(MethodCall(method, arguments)),
              (ByteData? _) {},
            );
      }

      await fromRunner('control', <String, Object?>{'action': 'stop'});
      await fromRunner('control', <String, Object?>{
        'action': 'start',
        'folder': '/b',
      });
      await fromRunner('control', <String, Object?>{
        'action': 'select_folder',
        'folder': '/c',
      });
      await fromRunner('control', <String, Object?>{'action': 'browse'});
      // The workspace actions are gone.
      await fromRunner('control', <String, Object?>{
        'action': 'select_workspace',
        'workspace_uuid': 'w3',
      });
      // The old desktop control actions are not controls of this app.
      await fromRunner('control', <String, Object?>{'action': 'pause'});
      await fromRunner('control', <String, Object?>{'action': 'launch'});
      await fromRunner('control', <String, Object?>{'action': 'hide'});
      // The runners still report the old collapsed flag; it is ignored.
      await fromRunner('placement', <String, Object?>{
        'x': 10.0,
        'y': 20.0,
        'collapsed': true,
      });
      expect(seen, <String>[
        'stop',
        'start /b',
        'select_folder /c',
        'browse',
        'hide',
        'placement 10,20,0',
      ]);
    });

    test('a runner without an island reports no capabilities', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      final IslandCapabilities capabilities =
          await MethodChannelIslandPlatform(channel).capabilities();
      expect(capabilities.available, isFalse);
      expect(capabilities.hiddenFromCapture, isFalse);
    });
  });
}

final class _Events implements IslandEvents {
  _Events(this.seen);

  final List<String> seen;

  @override
  void onControl(MeetingControl control) => seen.add(
    control.folder == null
        ? control.action.wire
        : '${control.action.wire} ${control.folder}',
  );

  @override
  void onPlacement(IslandPlacement placement) =>
      seen.add('placement ${placement.encode()}');
}
