import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/meeting_island/island_platform.dart';
import 'package:unified_app/features/meeting_island/island_view.dart';
import 'package:unified_app/features/meeting_island/meeting_state.dart';

const MethodChannel _channel = MethodChannel('test/island_view');

/// The recording began 12 minutes 34 seconds before this.
final DateTime _now = DateTime.utc(2026, 12, 5, 14, 42, 34);
final DateTime _startedAt = DateTime.utc(2026, 12, 5, 14, 30);

/// One row: 4 + 32 + 4.
const Size _compact = Size(380, 40);

/// The prompt: title row and folder field, 4 + 32 + 4 + 32 + 4.
const Size _detected = Size(380, 76);

/// The prompt with the list of three folders and "Choose another folder..."
/// open: 76 + 4 + (4 * 32 + 3 * 4).
const Size _detectedOpen = Size(380, 220);

const String _defaultPath = r'C:\Users\me\Docs\Meetings';

const List<MeetingFolder> _folders = <MeetingFolder>[
  MeetingFolder(path: _defaultPath, isDefault: true),
  MeetingFolder(path: r'D:\Notes'),
  MeetingFolder(path: r'C:\Temp\meetings', temporary: true),
];

MeetingState _state({
  MeetingPhase phase = MeetingPhase.recording,
  String app = 'Zoom',
  String folder = _defaultPath,
  String? selected,
  List<MeetingFolder> folders = _folders,
  bool temporary = false,
  String message = '',
  String fileName = '',
  String savedLocation = '',
  bool paused = false,
  String filePath = '',
}) => MeetingState(
  phase: phase,
  app: app,
  folder: folder,
  selectedFolder: selected,
  defaultFolder: _defaultPath,
  folders: folders,
  temporary: temporary,
  startedAt: phase == MeetingPhase.recording ? _startedAt : null,
  elapsedSeconds: 754,
  fileName: fileName,
  savedLocation: savedLocation,
  message: message,
  paused: paused,
  filePath: filePath,
);

Map<String, Object?> _payload(MeetingState state) => <String, Object?>{
  'state': state.toMap(),
  'look': const IslandLook(seedColor: Color(0xFF0067C0), dark: false).toMap(),
};

/// Plays the runner: answers `ready`, answers `tooltip` with [tooltipAnswer]
/// (or throws [MissingPluginException] when [tooltipMissing]) and records
/// everything the view sends.
final class _Runner {
  _Runner(this.initial, {this.tooltipAnswer, this.tooltipMissing = false});

  Map<String, Object?> initial;
  Object? tooltipAnswer;
  bool tooltipMissing;
  final List<MethodCall> calls = <MethodCall>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (MethodCall call) async {
          calls.add(call);
          if (call.method == 'tooltip') {
            if (tooltipMissing) throw MissingPluginException();
            return tooltipAnswer;
          }
          return call.method == 'ready' ? initial : null;
        });
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }

  Iterable<MethodCall> of(String method) =>
      calls.where((MethodCall c) => c.method == method);

  /// What the view asked the runner to resize to, as `width x height`.
  List<String> get resizes => of('resize')
      .map((MethodCall c) {
        final Map<Object?, Object?> a = c.arguments as Map<Object?, Object?>;
        return '${a['width']}x${a['height']}';
      })
      .toList();

  /// The window size the view asked for last.
  Size? get lastResize {
    if (of('resize').isEmpty) return null;
    final Map<Object?, Object?> a =
        of('resize').last.arguments as Map<Object?, Object?>;
    return Size(
      (a['width']! as num).toDouble(),
      (a['height']! as num).toDouble(),
    );
  }

  /// The controls the view sent, as their maps.
  List<Object?> get controls =>
      of('control').map((MethodCall c) => c.arguments).toList();

  /// The `text` of every `tooltip` call, in order (null hides it).
  List<String?> get tooltips => of('tooltip')
      .map((MethodCall c) => (c.arguments as Map<Object?, Object?>)['text'] as String?)
      .toList();

  /// The runner pushing a new state to the view.
  Future<void> push(Map<String, Object?> payload) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _channel.name,
          _channel.codec.encodeMethodCall(MethodCall('state', payload)),
          (ByteData? _) {},
        );
  }
}

/// The widget that names itself [label] for assistive technology.
Finder _labelled(String label) => find.byWidgetPredicate(
  (Widget widget) =>
      widget is Semantics && widget.properties.label == label,
);

Finder _key(String key) => find.byKey(ValueKey<String>(key));

Future<_Runner> _open(
  WidgetTester tester,
  Map<String, Object?> payload, {
  Size size = _compact,
  DateTime Function()? clock,
  Object? tooltipAnswer,
  bool tooltipMissing = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final _Runner runner = _Runner(
    payload,
    tooltipAnswer: tooltipAnswer,
    tooltipMissing: tooltipMissing,
  )..install();
  addTearDown(runner.uninstall);
  await tester.pumpWidget(
    IslandViewApp(channel: _channel, clock: clock ?? () => _now),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return runner;
}

/// Pushes a state and makes the window the size the view asked for.
Future<void> _pushAndResize(
  WidgetTester tester,
  _Runner runner,
  Map<String, Object?> payload,
  Size size,
) async {
  tester.view.physicalSize = size;
  await runner.push(payload);
  await tester.pump();
}

/// Plays the runner resizing the window to what the view last asked for.
Future<void> _followResize(WidgetTester tester, _Runner runner) async {
  tester.view.physicalSize = runner.lastResize!;
  await tester.pump();
}

/// Lets the (mock) channel calls and what follows them finish.
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

/// Opens the folder list of a detected island and follows the resize.
Future<_Runner> _openPicker(
  WidgetTester tester, {
  MeetingState? state,
  Size size = _detected,
}) async {
  final _Runner runner = await _open(
    tester,
    _payload(state ?? _state(phase: MeetingPhase.detected)),
    size: size,
  );
  await tester.tap(_key('island-folder-field'));
  await tester.pump();
  await _followResize(tester, runner);
  return runner;
}

ColorScheme _colors(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(IslandPanel))).colorScheme;

/// A mouse pointer, moved on to [target].
Future<TestGesture> _hover(WidgetTester tester, Finder target) async {
  final TestGesture mouse = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await mouse.addPointer(location: const Offset(1, 1));
  addTearDown(mouse.removePointer);
  await tester.pump();
  await mouse.moveTo(tester.getCenter(target));
  await _settle(tester);
  return mouse;
}

void main() {
  group('the metrics', () {
    test('the prompt is 76 px high, one row 40', () {
      expect(IslandMetrics.compactHeight, 40);
      expect(IslandMetrics.detectedHeight, 4 + 32 + 4 + 32 + 4);
      expect(IslandMetrics.detectedHeight, 76);
    });

    test('the open list has the folders plus "Choose another folder..." and '
        'shows at most five rows', () {
      // One folder: two rows. 2 * 32 + 4.
      expect(IslandMetrics.listHeight(1), 68);
      // Three folders: four rows. 4 * 32 + 3 * 4.
      expect(IslandMetrics.listHeight(3), 140);
      expect(IslandMetrics.detectedOpenHeight(3), 220);
      // Four folders and beyond: five rows, 5 * 32 + 4 * 4.
      expect(IslandMetrics.listHeight(4), 176);
      expect(IslandMetrics.listHeight(16), 176);
      expect(IslandMetrics.detectedOpenHeight(16), 256);
    });

    test('only the prompt has more than one row', () {
      final MeetingState recording = _state();
      expect(IslandMetrics.size(meeting: recording), _compact);
      expect(
        IslandMetrics.size(meeting: recording, pickerOpen: true),
        _compact,
      );
      final MeetingState prompt = _state(phase: MeetingPhase.detected);
      expect(IslandMetrics.size(meeting: prompt), _detected);
      expect(
        IslandMetrics.size(meeting: prompt, pickerOpen: true),
        _detectedOpen,
      );
    });
  });

  group('the prompt (detected)', () {
    testWidgets('Dismiss, the title and Record on one row, the folder picker '
        'under it and nothing else', (WidgetTester tester) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      expect(find.text('Meeting note taker · Zoom'), findsOneWidget);
      expect(_key('island-record'), findsOneWidget);
      expect(_key('island-dismiss'), findsOneWidget);
      // The "Saved to ..." line is gone.
      expect(find.textContaining('Saved to'), findsNothing);
      expect(_key('island-save-target'), findsNothing);
      // No recording yet: no clock, no dot, no Stop, nothing to hide.
      expect(_key('island-clock'), findsNothing);
      expect(_key('island-dot'), findsNothing);
      expect(_key('island-stop'), findsNothing);
      expect(_key('island-hide'), findsNothing);
      // The window opens one row high and grows for the second row.
      expect(runner.resizes, <String>['380.0x76.0']);
    });

    testWidgets('the title has no app when there is none', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected, app: '')),
        size: _detected,
      );
      expect(find.text('Meeting note taker'), findsOneWidget);
    });

    testWidgets('the layout is 4 px padding and 4 px between every pair of '
        'elements, Dismiss first', (WidgetTester tester) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      expect(
        tester.getRect(find.byType(IslandPanel)),
        const Rect.fromLTWH(0, 0, 380, 76),
      );
      final Rect dismiss = tester.getRect(_key('island-dismiss'));
      final Rect record = tester.getRect(_key('island-record'));
      final Rect title = tester.getRect(_key('island-title'));
      final Rect field = tester.getRect(_key('island-folder-field'));
      // Dismiss is in the top-left corner, 4 px from the top and the left.
      expect(dismiss, const Rect.fromLTWH(4, 4, 32, 32));
      // Record is at the right, 4 px from the top and the right edge.
      expect(record, const Rect.fromLTWH(380 - 4 - 32, 4, 32, 32));
      // The title sits between them, 4 px from each.
      expect(title.left, dismiss.right + 4);
      expect(title.right, lessThanOrEqualTo(record.left - 4));
      expect(dismiss.left, lessThan(title.left));
      expect(title.right, lessThan(record.left));
      // The folder field: 4 px under the first row, 4 px from both edges, 32 px.
      expect(field, const Rect.fromLTWH(4, 4 + 32 + 4, 380 - 8, 32));
    });

    testWidgets('the island has no border and the scaffold background', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      final DecoratedBox box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(IslandPanel),
          matching: find.byType(DecoratedBox),
        ).first,
      );
      final ShapeDecoration decoration = box.decoration as ShapeDecoration;
      final RoundedRectangleBorder shape =
          decoration.shape as RoundedRectangleBorder;
      expect(shape.borderRadius, AppRadii.standard);
      expect(shape.side, BorderSide.none);
      expect(
        decoration.color,
        Theme.of(tester.element(find.byType(IslandPanel))).scaffoldBackgroundColor,
      );
    });

    testWidgets('the buttons are flat compact kit icon buttons with a '
        'tooltip', (WidgetTester tester) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      final ColorScheme colors = _colors(tester);
      final AppIconButton record = tester.widget<AppIconButton>(
        _key('island-record'),
      );
      expect(record.outlined, isFalse);
      expect(record.size, AppIconButtonSize.compact);
      expect(record.tooltip, IslandLabels.record);
      expect(record.foregroundColor, colors.error);
      expect(record.icon, Icons.mic_rounded);
      final AppIconButton dismiss = tester.widget<AppIconButton>(
        _key('island-dismiss'),
      );
      expect(dismiss.outlined, isFalse);
      expect(dismiss.size, AppIconButtonSize.compact);
      expect(dismiss.tooltip, IslandLabels.dismiss);
      expect(dismiss.icon, Icons.close_rounded);
      expect(find.byType(AppIconButton), findsNWidgets(2));
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(_labelled(IslandLabels.record), findsOneWidget);
      expect(_labelled(IslandLabels.dismiss), findsOneWidget);
    });

    testWidgets('the window is the content: Flutter tooltips never show', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      final TooltipVisibility visibility = tester.widget<TooltipVisibility>(
        find.byType(TooltipVisibility),
      );
      expect(visibility.visible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Record starts in the folder that is shown', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      await tester.tap(_key('island-record'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'start', 'folder': _defaultPath},
      ]);
    });

    testWidgets('Dismiss sends dismiss', (WidgetTester tester) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      await tester.tap(_key('island-dismiss'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'dismiss'},
      ]);
    });

    testWidgets('the view shows the folder the engine reports, and Record '
        'sends it', (WidgetTester tester) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      await _pushAndResize(
        tester,
        runner,
        _payload(
          _state(
            phase: MeetingPhase.detected,
            folder: r'D:\Notes',
            selected: r'D:\Notes',
          ),
        ),
        _detected,
      );
      expect(find.text('Notes'), findsOneWidget);
      await tester.tap(_key('island-record'));
      await tester.pump();
      expect(runner.controls.last, <String, Object?>{
        'action': 'start',
        'folder': r'D:\Notes',
      });
    });
  });

  group('the folder picker', () {
    testWidgets('is a borderless filled field with the folder name, the '
        'path above it dimmed and a dropdown arrow', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
      );
      final ColorScheme colors = _colors(tester);
      final Finder field = _key('island-folder-field');
      // The last folder name in normal weight, the parent path dimmed.
      final Text name = tester.widget<Text>(_key('island-folder-name'));
      expect(name.data, 'Meetings');
      expect(name.style?.fontWeight, isNot(FontWeight.w600));
      final Text parent = tester.widget<Text>(_key('island-folder-parent'));
      expect(parent.data, r'C:\Users\me\Docs');
      expect(parent.style?.color, colors.onSurfaceVariant);
      expect(parent.overflow, TextOverflow.ellipsis);
      expect(parent.maxLines, 1);
      expect(
        tester.getRect(_key('island-folder-name')).left,
        lessThan(tester.getRect(_key('island-folder-parent')).left),
      );
      final Icon arrow = tester.widget<Icon>(_key('island-folder-arrow'));
      expect(arrow.icon, Icons.arrow_drop_down_rounded);
      // The kit's field look, with no border.
      final Material material = tester.widget<Material>(
        find.ancestor(of: field, matching: find.byType(Material)).first,
      );
      expect(material.color, colors.surfaceContainerLowest);
      final RoundedRectangleBorder shape =
          material.shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, AppRadii.standard);
      expect(shape.side, BorderSide.none);
      // No list yet.
      expect(_key('island-folder-list'), findsNothing);
    });

    testWidgets('opening it asks the window to grow and lists the folders '
        'and "Choose another folder..."', (WidgetTester tester) async {
      final _Runner runner = await _openPicker(tester);
      expect(runner.lastResize, _detectedOpen);
      expect(
        tester.widget<Icon>(_key('island-folder-arrow')).icon,
        Icons.arrow_drop_up_rounded,
      );
      expect(_key('island-folder-list'), findsOneWidget);
      for (final MeetingFolder folder in _folders) {
        expect(
          _key('island-folder-option-${folder.path}'),
          findsOneWidget,
          reason: folder.path,
        );
      }
      // The current folder has the check mark, the default one the tag.
      expect(_key('island-folder-check-$_defaultPath'), findsOneWidget);
      expect(_key(r'island-folder-check-D:\Notes'), findsNothing);
      expect(
        find.descendant(
          of: _key('island-folder-option-$_defaultPath'),
          matching: find.text('Default'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key(r'island-folder-option-D:\Notes'),
          matching: find.byType(AppBadge),
        ),
        findsNothing,
      );
      // A temporary folder says so.
      expect(
        find.descendant(
          of: _key(r'island-folder-option-C:\Temp\meetings'),
          matching: find.text('Temporary'),
        ),
        findsOneWidget,
      );
      // The last row.
      expect(_key('island-folder-browse'), findsOneWidget);
      expect(find.text('Choose another folder...'), findsOneWidget);
      expect(runner.controls, isEmpty);
    });

    testWidgets('the rows are 32 px high and 4 px apart, "Choose another '
        'folder..." last', (WidgetTester tester) async {
      await _openPicker(tester);
      final Rect field = tester.getRect(_key('island-folder-field'));
      final Rect one = tester.getRect(
        _key('island-folder-option-$_defaultPath'),
      );
      final Rect two = tester.getRect(_key(r'island-folder-option-D:\Notes'));
      final Rect three = tester.getRect(
        _key(r'island-folder-option-C:\Temp\meetings'),
      );
      final Rect browse = tester.getRect(_key('island-folder-browse'));
      for (final Rect row in <Rect>[one, two, three, browse]) {
        expect(row.height, 32);
        expect(row.left, 4);
        expect(row.width, 380 - 8);
      }
      expect(one.top, field.bottom + 4);
      expect(two.top, one.bottom + 4);
      expect(three.top, two.bottom + 4);
      expect(browse.top, three.bottom + 4);
      expect(browse.bottom, 220 - 4);
      expect(tester.getRect(find.byType(IslandPanel)).height, 220);
    });

    testWidgets('choosing a folder sends select_folder and closes the list', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _openPicker(tester);
      await tester.tap(_key(r'island-folder-option-D:\Notes'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'select_folder', 'folder': r'D:\Notes'},
      ]);
      expect(_key('island-folder-list'), findsNothing);
      expect(runner.lastResize, _detected);
      await _followResize(tester, runner);
      // The island changes only when the engine says so.
      expect(find.text('Meetings'), findsOneWidget);
      await _pushAndResize(
        tester,
        runner,
        _payload(
          _state(
            phase: MeetingPhase.detected,
            folder: r'D:\Notes',
            selected: r'D:\Notes',
          ),
        ),
        _detected,
      );
      expect(find.text('Notes'), findsOneWidget);
    });

    testWidgets('"Choose another folder..." sends the local browse action '
        'and closes the list', (WidgetTester tester) async {
      final _Runner runner = await _openPicker(tester);
      await tester.tap(_key('island-folder-browse'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'browse'},
      ]);
      expect(_key('island-folder-list'), findsNothing);
      expect(runner.lastResize, _detected);
    });

    testWidgets('Escape closes the list without choosing', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _openPicker(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_key('island-folder-list'), findsNothing);
      expect(runner.controls, isEmpty);
      expect(runner.lastResize, _detected);
    });

    testWidgets('activating the field again closes the list without '
        'choosing', (WidgetTester tester) async {
      final _Runner runner = await _openPicker(tester);
      await tester.tap(_key('island-folder-field'));
      await tester.pump();
      expect(_key('island-folder-list'), findsNothing);
      expect(runner.controls, isEmpty);
      expect(runner.lastResize, _detected);
    });

    testWidgets('the list scrolls beyond five rows', (
      WidgetTester tester,
    ) async {
      final List<MeetingFolder> many = <MeetingFolder>[
        for (int i = 1; i <= 7; i++) MeetingFolder(path: '/folder/$i'),
      ];
      final _Runner runner = await _openPicker(
        tester,
        state: _state(
          phase: MeetingPhase.detected,
          folder: '/folder/1',
          folders: many,
        ),
      );
      // Five rows and four gaps: 76 + 4 + 176.
      expect(runner.lastResize, const Size(380, 256));
      final ScrollableState scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: _key('island-folder-list'),
          matching: find.byType(Scrollable),
        ),
      );
      // Eight rows (seven folders and "Choose another folder...") and seven
      // gaps (284) in 176 px.
      expect(scrollable.position.maxScrollExtent, 108);
      expect(scrollable.position.viewportDimension, 176);
    });

    testWidgets('a state that leaves detected closes the list', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _openPicker(tester);
      await _pushAndResize(tester, runner, _payload(_state()), _compact);
      expect(_key('island-folder-list'), findsNothing);
      expect(runner.lastResize, _compact);
      expect(find.text('12:34'), findsOneWidget);
    });
  });

  group('recording', () {
    testWidgets('a calm red dot, the clock, the folder, Stop and Hide', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(tester, _payload(_state()));
      expect(_key('island-dot'), findsOneWidget);
      expect(_key('island-spinner'), findsNothing);
      expect(find.text('12:34'), findsOneWidget);
      expect(find.text('Meetings'), findsOneWidget);
      expect(_key('island-message'), findsNothing);
      expect(_labelled(IslandLabels.stop), findsOneWidget);
      expect(_labelled(IslandLabels.hide), findsOneWidget);
      expect(_key('island-record'), findsNothing);
      expect(_key('island-folder-field'), findsNothing);
      // One row is the size the window opens with: nothing to resize.
      expect(runner.resizes, isEmpty);
      final Container dot = tester.widget<Container>(_key('island-dot'));
      final BoxDecoration decoration = dot.decoration! as BoxDecoration;
      expect(decoration.color, _colors(tester).error.withValues(alpha: 0.85));
    });

    testWidgets('Stop and Hide are flat compact kit icon buttons', (
      WidgetTester tester,
    ) async {
      await _open(tester, _payload(_state()));
      final AppIconButton stop = tester.widget<AppIconButton>(
        _key('island-stop'),
      );
      expect(stop.outlined, isFalse);
      expect(stop.size, AppIconButtonSize.compact);
      expect(stop.destructive, isTrue);
      expect(stop.icon, Icons.stop_rounded);
      expect(stop.tooltip, IslandLabels.stop);
      final AppIconButton hide = tester.widget<AppIconButton>(
        _key('island-hide'),
      );
      expect(hide.outlined, isFalse);
      expect(hide.size, AppIconButtonSize.compact);
      expect(hide.icon, Icons.remove_rounded);
      expect(hide.tooltip, 'Hide');
      expect(find.byType(AppIconButton), findsNWidgets(3)); // Pause, Stop, Hide
    });

    testWidgets('the layout is 4 px padding and 4 px between every pair of '
        'elements', (WidgetTester tester) async {
      await _open(tester, _payload(_state()));
      expect(
        tester.getRect(find.byType(IslandPanel)),
        const Rect.fromLTWH(0, 0, 380, 40),
      );
      final Rect hide = tester.getRect(_key('island-hide'));
      final Rect stop = tester.getRect(_key('island-stop'));
      expect(hide, const Rect.fromLTWH(380 - 4 - 32, 4, 32, 32));
      expect(stop, Rect.fromLTWH(hide.left - 4 - 32, 4, 32, 32));
      final Rect pause = tester.getRect(_key('island-pause'));
      expect(pause, Rect.fromLTWH(stop.left - 4 - 32, 4, 32, 32));
      final Rect clock = tester.getRect(_key('island-clock'));
      expect(clock.left, 4 + 20 + 4);
      final Rect name = tester.getRect(_key('island-folder'));
      expect(name.left, clock.right + 4);
      expect(name.right, lessThanOrEqualTo(pause.left - 4));
    });

    testWidgets('shows the message in one line when there is one', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(
          _state(message: 'Only your microphone is recorded: nobody else.'),
        ),
      );
      expect(
        find.text('Only your microphone is recorded: nobody else.'),
        findsOneWidget,
      );
      final Text message = tester.widget<Text>(_key('island-message'));
      expect(message.maxLines, 1);
      expect(message.overflow, TextOverflow.ellipsis);
    });

    testWidgets('Stop sends stop', (WidgetTester tester) async {
      final _Runner runner = await _open(tester, _payload(_state()));
      await tester.tap(_key('island-stop'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'stop'},
      ]);
    });

    testWidgets('Pause is a flat kit icon button like Stop; it pauses and, '
        'once paused, continues', (WidgetTester tester) async {
      final _Runner runner = await _open(tester, _payload(_state()));
      final AppIconButton pause = tester.widget<AppIconButton>(
        _key('island-pause'),
      );
      final AppIconButton stop = tester.widget<AppIconButton>(
        _key('island-stop'),
      );
      expect(pause.icon, Icons.pause_rounded);
      expect(pause.tooltip, IslandLabels.pause);
      expect(pause.outlined, stop.outlined);
      expect(pause.size, stop.size);
      await tester.tap(_key('island-pause'));
      await tester.pump();
      expect(runner.controls.last, <String, Object?>{'action': 'pause'});
      await _pushAndResize(
        tester,
        runner,
        _payload(_state(paused: true)),
        _compact,
      );
      final AppIconButton resume = tester.widget<AppIconButton>(
        _key('island-pause'),
      );
      expect(resume.icon, Icons.play_arrow_rounded);
      expect(resume.tooltip, IslandLabels.resume);
      expect(_key('island-dot-paused'), findsOneWidget);
      expect(
        find.text('Paused. Nothing is heard until you continue.'),
        findsOneWidget,
      );
      await tester.tap(_key('island-pause'));
      await tester.pump();
      expect(runner.controls.last, <String, Object?>{'action': 'resume'});
    });

    testWidgets('the clock stands still while paused', (
      WidgetTester tester,
    ) async {
      DateTime now = _now;
      await _open(tester, _payload(_state(paused: true)), clock: () => now);
      expect(find.text('12:34'), findsOneWidget);
      now = now.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('12:34'), findsOneWidget);
    });

    testWidgets('Hide sends the local hide action, and changes nothing here', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(tester, _payload(_state()));
      await tester.tap(_key('island-hide'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'hide'},
      ]);
      expect(runner.resizes, isEmpty);
      expect(_key('island-stop'), findsOneWidget);
    });

    testWidgets('the clock ticks locally from started_at', (
      WidgetTester tester,
    ) async {
      DateTime now = _now;
      await _open(tester, _payload(_state()), clock: () => now);
      expect(find.text('12:34'), findsOneWidget);
      now = now.add(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('12:36'), findsOneWidget);
      expect(find.text('12:34'), findsNothing);
    });
  });

  group('saving, saved and error', () {
    testWidgets('saving shows a spinner and no buttons', (
      WidgetTester tester,
    ) async {
      await _open(tester, _payload(_state(phase: MeetingPhase.saving)));
      expect(_key('island-spinner'), findsOneWidget);
      expect(find.text('Saving the meeting notes'), findsOneWidget);
      expect(find.byType(AppIconButton), findsNothing);
    });

    testWidgets('saved shows the file and keeps a Hide button that sends '
        'dismiss', (WidgetTester tester) async {
      final _Runner runner = await _open(
        tester,
        _payload(
          _state(
            phase: MeetingPhase.saved,
            fileName: '2026-12-05 14-30 Zoom meeting.md',
            savedLocation: r'D:\Notes',
          ),
        ),
      );
      expect(find.text('Meeting notes saved'), findsOneWidget);
      expect(
        find.text(r'2026-12-05 14-30 Zoom meeting.md in D:\Notes'),
        findsOneWidget,
      );
      final AppIconButton hide = tester.widget<AppIconButton>(
        _key('island-hide'),
      );
      expect(hide.icon, Icons.remove_rounded);
      expect(hide.tooltip, IslandLabels.hide);
      expect(hide.outlined, isFalse);
      expect(hide.size, AppIconButtonSize.compact);
      // In saved the engine goes idle on dismiss, which closes the island.
      await tester.tap(_key('island-hide'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'dismiss'},
      ]);
    });

    testWidgets('saved offers Open the notes and Open the folder', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(
        tester,
        _payload(
          _state(
            phase: MeetingPhase.saved,
            fileName: 'notes.md',
            savedLocation: r'D:\Notes',
            filePath: r'D:\Notes\notes.md',
          ),
        ),
      );
      expect(
        tester.widget<AppIconButton>(_key('island-open-file')).tooltip,
        IslandLabels.openFile,
      );
      expect(
        tester.widget<AppIconButton>(_key('island-open-folder')).tooltip,
        IslandLabels.openFolder,
      );
      await tester.tap(_key('island-open-file'));
      await tester.pump();
      await tester.tap(_key('island-open-folder'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'open_file'},
        <String, Object?>{'action': 'open_folder'},
      ]);
    });

    testWidgets('saved without a file path has no Open buttons', (
      WidgetTester tester,
    ) async {
      await _open(tester, _payload(_state(phase: MeetingPhase.saved)));
      expect(_key('island-open-file'), findsNothing);
      expect(_key('island-open-folder'), findsNothing);
      expect(_key('island-hide'), findsOneWidget);
    });

    testWidgets('error shows the message and a Hide button that sends '
        'dismiss', (WidgetTester tester) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.error, message: 'No microphone.')),
      );
      expect(find.text('No microphone.'), findsOneWidget);
      expect(_key('island-error-icon'), findsOneWidget);
      expect(_key('island-dismiss'), findsNothing);
      expect(
        tester.widget<AppIconButton>(_key('island-hide')).icon,
        Icons.remove_rounded,
      );
      await tester.tap(_key('island-hide'));
      await tester.pump();
      expect(runner.controls, <Object?>[
        <String, Object?>{'action': 'dismiss'},
      ]);
    });
  });

  group('tooltips', () {
    testWidgets('the view asks the runner for a native tooltip on enter and '
        'clears it on exit; with `true` there is no inline hint', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state(phase: MeetingPhase.detected)),
        size: _detected,
        tooltipAnswer: true,
      );
      final TestGesture mouse = await _hover(tester, _key('island-record'));
      expect(runner.tooltips, <String?>[IslandLabels.record]);
      expect(
        runner.of('tooltip').first.arguments,
        <String, Object?>{'text': IslandLabels.record},
      );
      expect(_key('island-hint'), findsNothing);
      expect(find.text(IslandLabels.record), findsNothing);
      expect(find.text('Meeting note taker · Zoom'), findsOneWidget);

      await mouse.moveTo(const Offset(150, 20));
      await _settle(tester);
      expect(runner.tooltips, <String?>[IslandLabels.record, null]);
      expect(
        runner.of('tooltip').last.arguments,
        <String, Object?>{'text': null},
      );
      expect(_key('island-hint'), findsNothing);
    });

    testWidgets('moving from one button to the next shows the new label', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state()),
        tooltipAnswer: true,
      );
      final TestGesture mouse = await _hover(tester, _key('island-stop'));
      await mouse.moveTo(tester.getCenter(_key('island-hide')));
      await _settle(tester);
      expect(
        runner.tooltips.whereType<String>().toList(),
        <String>[IslandLabels.stop, IslandLabels.hide],
      );
    });

    for (final (String name, Object? answer, bool missing) in <(String, Object?, bool)>[
      ('false', false, false),
      ('null', null, false),
      ('a missing plugin', null, true),
    ]) {
      testWidgets('an answer of $name falls back to the inline hint', (
        WidgetTester tester,
      ) async {
        await _open(
          tester,
          _payload(_state(phase: MeetingPhase.detected)),
          size: _detected,
          tooltipAnswer: answer,
          tooltipMissing: missing,
        );
        final TestGesture mouse = await _hover(tester, _key('island-record'));
        expect(_key('island-hint'), findsOneWidget);
        expect(find.text(IslandLabels.record), findsOneWidget);
        expect(find.text('Meeting note taker · Zoom'), findsNothing);

        await mouse.moveTo(tester.getCenter(_key('island-dismiss')));
        await _settle(tester);
        expect(find.text(IslandLabels.dismiss), findsOneWidget);
        expect(find.text(IslandLabels.record), findsNothing);

        await mouse.moveTo(const Offset(150, 20));
        await _settle(tester);
        expect(_key('island-hint'), findsNothing);
        expect(find.text('Meeting note taker · Zoom'), findsOneWidget);
      });
    }

    testWidgets('the inline hint replaces the message while recording', (
      WidgetTester tester,
    ) async {
      await _open(
        tester,
        _payload(_state(message: 'Only your microphone is recorded.')),
      );
      final TestGesture mouse = await _hover(tester, _key('island-stop'));
      expect(find.text(IslandLabels.stop), findsOneWidget);
      expect(_key('island-hint'), findsOneWidget);
      expect(find.text('Only your microphone is recorded.'), findsNothing);

      await mouse.moveTo(tester.getCenter(_key('island-clock')));
      await _settle(tester);
      expect(_key('island-hint'), findsNothing);
      expect(find.text('Only your microphone is recorded.'), findsOneWidget);
    });

    testWidgets('the capability is cached after the first answer', (
      WidgetTester tester,
    ) async {
      final _Runner runner = await _open(
        tester,
        _payload(_state()),
        tooltipAnswer: false,
      );
      final TestGesture mouse = await _hover(tester, _key('island-stop'));
      expect(runner.tooltips, hasLength(1));
      await mouse.moveTo(tester.getCenter(_key('island-hide')));
      await _settle(tester);
      await mouse.moveTo(tester.getCenter(_key('island-clock')));
      await _settle(tester);
      // The runner said no once: it is not asked again, and the hint shows.
      expect(runner.tooltips, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  });
}
