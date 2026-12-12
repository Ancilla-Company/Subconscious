import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'island_platform.dart';
import 'meeting_state.dart';

/// Size of the island in logical pixels. Everything is laid out on a 4 px
/// grid: [padding] on all four sides of the content and [gap] between every
/// pair of adjacent elements (rows, and items in a row), so the window height
/// follows from the content.
///
/// The runners create the window at [initialSize] (`kExpandedHeight` /
/// `expandedSize` in their island code), and the view asks them to resize it
/// for the state it shows and while the folder list is open.
abstract final class IslandMetrics {
  static const double width = 380;

  /// Space between the island's edge and its content, on every side.
  static const double padding = 4;

  /// Space between two adjacent elements, in a row or between rows.
  static const double gap = 4;

  /// The height of a row: the kit's compact button and a list row.
  static const double rowHeight = 32;

  /// The folder list shows this many rows; beyond that it scrolls.
  static const int maxListRows = 5;

  /// One row: recording, saving, saved and error. 4 + 32 + 4 = 40. This is the
  /// size the runners open the window with.
  static const double compactHeight = padding + rowHeight + padding;

  /// The prompt (detected state): the title row and the folder picker, 4 px
  /// apart. 4 + 32 + 4 + 32 + 4 = 76.
  static const double detectedHeight =
      padding + rowHeight + gap + rowHeight + padding;

  /// The height of the open folder list for [folders] entries. The list has
  /// one more row than that, "Choose another folder...", and shows up to
  /// [maxListRows] rows of [rowHeight] with a [gap] between them.
  static double listHeight(int folders) {
    final int rows = (folders + 1).clamp(1, maxListRows);
    return rows * rowHeight + (rows - 1) * gap;
  }

  /// The prompt with the folder list open below the field.
  static double detectedOpenHeight(int folders) =>
      detectedHeight - padding + gap + listHeight(folders) + padding;

  /// The size of the window for [meeting], with the folder list open or not.
  /// Only the detected state has a list.
  static Size size({required MeetingState meeting, bool pickerOpen = false}) {
    if (meeting.phase != MeetingPhase.detected) {
      return const Size(width, compactHeight);
    }
    return Size(
      width,
      pickerOpen && meeting.canChooseFolder
          ? detectedOpenHeight(meeting.folders.length)
          : detectedHeight,
    );
  }

  /// The size the runners open the window with.
  static const Size initialSize = Size(width, compactHeight);
}

/// Runs the island: the app started with [islandViewArgument] by the island's
/// own window. This is a second Flutter engine that only draws; the app's main
/// engine keeps the meeting state, talks to the engine and saves the position.
void runIslandView() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const IslandViewApp());
}

/// Whether [arguments] ask for the island's view instead of the app.
bool isIslandViewLaunch(List<String> arguments) =>
    arguments.contains(islandViewArgument);

/// The island's whole app: listens to the runner for state, draws
/// [IslandPanel], and reports the user's presses and drags back.
final class IslandViewApp extends StatefulWidget {
  const IslandViewApp({
    this.channel = const MethodChannel(islandViewChannelName),
    this.clock = DateTime.now,
    super.key,
  });

  final MethodChannel channel;

  /// The time for the recording clock; tests pass a fixed one.
  final DateTime Function() clock;

  @override
  State<IslandViewApp> createState() => _IslandViewAppState();
}

final class _IslandViewAppState extends State<IslandViewApp> {
  MeetingState? _meeting;
  IslandLook _look = const IslandLook(seedColor: AppColors.seed, dark: false);
  late DateTime _now = widget.clock();
  Timer? _ticker;
  Timer? _fade;
  bool _over = false;
  bool _down = false;
  bool _active = false;

  /// The folder list is open (detected state only).
  bool _pickerOpen = false;

  /// Whether the runner shows native tooltips; null until it first answered.
  bool? _nativeTooltips;

  /// The size the runner's window has, as far as this view knows.
  Size _hostSize = IslandMetrics.initialSize;

  @override
  void initState() {
    super.initState();
    widget.channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'state') _apply(call.arguments);
      return null;
    });
    widget.channel
        .invokeMethod<Object?>('ready')
        .then(_apply)
        .catchError((Object _) {});
    // The recording clock ticks here, from the time the recording began: the
    // engine does not send a frame every second.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_meeting?.isRecording != true) return;
      setState(() => _now = widget.clock());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _fade?.cancel();
    widget.channel.setMethodCallHandler(null);
    super.dispose();
  }

  void _apply(Object? payload) {
    if (!mounted || payload is! Map<Object?, Object?>) return;
    final MeetingState? meeting = MeetingState.tryFromMap(payload['state']);
    final IslandLook? look = IslandLook.tryFromMap(payload['look']);
    setState(() {
      if (meeting != null) _meeting = meeting;
      if (look != null) _look = look;
      // The list only exists in the prompt.
      if (_meeting?.canChooseFolder != true) _pickerOpen = false;
      _now = widget.clock();
    });
    _syncSize();
  }

  void _send(String method, [Map<String, Object?>? arguments]) {
    unawaited(
      widget.channel
          .invokeMethod<Object?>(method, arguments)
          .then<void>((Object? _) {})
          .catchError((Object _) {}),
    );
  }

  /// Asks the runner to show (or, for null, hide) its native tooltip. Returns
  /// whether the runner can: the answer `true` of the first call is kept, and
  /// anything else (false, null, no such method, an error) means the panel
  /// shows the label inline instead.
  Future<bool> _tooltip(String? text) async {
    if (_nativeTooltips == false) return false;
    try {
      final Object? answer = await widget.channel.invokeMethod<Object?>(
        'tooltip',
        <String, Object?>{'text': text},
      );
      return _nativeTooltips = answer == true;
    } on Object {
      return _nativeTooltips = false;
    }
  }

  /// Asks the runner for the window size the shown state needs. The window is
  /// exactly as big as the island, so what is outside it stays clickable.
  void _syncSize() {
    final MeetingState? meeting = _meeting;
    if (meeting == null) return;
    final Size size = IslandMetrics.size(
      meeting: meeting,
      pickerOpen: _pickerOpen,
    );
    if (_hostSize == size) return;
    _hostSize = size;
    _send('resize', <String, Object?>{
      'width': size.width,
      'height': size.height,
    });
  }

  /// The island is half transparent so it never hides what is behind it, and
  /// fully opaque while the pointer is on it or a button is pressed.
  void _setPointer({bool? over, bool? down}) {
    _over = over ?? _over;
    _down = down ?? _down;
    _fade?.cancel();
    if (_over || _down) {
      _setActive(true);
    } else if (over == false) {
      // The pointer left: a short grace period, so crossing the gap between two
      // buttons or a drag that outruns the window does not flicker.
      _fade = Timer(const Duration(milliseconds: 600), () => _setActive(false));
    } else {
      _setActive(false); // a press ended with the pointer elsewhere (a touch)
    }
  }

  void _setActive(bool active) {
    if (_active == active) return;
    _active = active;
    _send('active', <String, Object?>{'active': active});
  }

  void _setPickerOpen(bool open) {
    if (_pickerOpen == open) return;
    setState(() => _pickerOpen = open);
    _syncSize();
  }

  void _control(MeetingControl control) {
    // Choosing a folder (or asking for the folder dialog) closes the list; the
    // engine's echo says which folder is selected.
    if (control.action == MeetingControlAction.selectFolder ||
        control.action == MeetingControlAction.browse) {
      _setPickerOpen(false);
    }
    _send('control', control.toMap());
  }

  @override
  Widget build(BuildContext context) {
    final MeetingState? meeting = _meeting;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      color: Colors.transparent,
      // The island is a floating desktop window, driven by a mouse: its
      // controls keep their compact desktop size, whatever the host platform
      // name says (touch platforms would grow every button to 44-48 dp).
      theme: AppTheme.light(
        seedColor: _look.seedColor,
        monochrome: _look.monochrome,
      ).copyWith(platform: TargetPlatform.windows),
      darkTheme: AppTheme.dark(
        seedColor: _look.seedColor,
        monochrome: _look.monochrome,
      ).copyWith(platform: TargetPlatform.windows),
      themeMode: _look.dark ? ThemeMode.dark : ThemeMode.light,
      home: Material(
        type: MaterialType.transparency,
        child: meeting == null
            ? const SizedBox.shrink()
            : MouseRegion(
                onEnter: (_) => _setPointer(over: true),
                onExit: (_) => _setPointer(over: false),
                child: Listener(
                  onPointerDown: (_) => _setPointer(down: true),
                  onPointerUp: (_) => _setPointer(down: false),
                  onPointerCancel: (_) => _setPointer(down: false),
                  child: IslandPanel(
                    meeting: meeting,
                    now: _now,
                    pickerOpen: _pickerOpen,
                    onTogglePicker: () => _setPickerOpen(!_pickerOpen),
                    onClosePicker: () => _setPickerOpen(false),
                    onControl: _control,
                    onTooltip: _tooltip,
                    onDragStart: () => _send('dragStart'),
                    onDragUpdate: () => _send('dragMove'),
                    onDragEnd: () => _send('dragEnd'),
                  ),
                ),
              ),
      ),
    );
  }
}

/// The island itself: a borderless rectangle with the app's corner radius
/// showing what the meeting recorder is doing and the buttons the state offers
/// (see contracts.md, section 10). It fills the space it is given.
///
/// Every button is a flat compact `AppIconButton`. The window is exactly as
/// big as the panel, so Flutter's tooltip would be clipped: it is switched off
/// and [onTooltip] asks the runner for a native one. Only when the runner
/// cannot, the label of the button under the pointer is shown inline.
final class IslandPanel extends StatefulWidget {
  const IslandPanel({
    required this.meeting,
    required this.now,
    required this.onControl,
    this.pickerOpen = false,
    this.onTogglePicker,
    this.onClosePicker,
    this.onTooltip,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    super.key,
  });

  final MeetingState meeting;

  /// The time the recording clock counts to.
  final DateTime now;
  final ValueChanged<MeetingControl> onControl;

  /// The folder list under the picker field is open.
  final bool pickerOpen;

  /// The picker field was activated: open the list, or close it when open.
  final VoidCallback? onTogglePicker;

  /// Escape: close the list without choosing.
  final VoidCallback? onClosePicker;

  /// Shows the native tooltip [text] (null hides it) and tells whether the
  /// runner did. When null, or when it answers false, the label is shown
  /// inline.
  final Future<bool> Function(String? text)? onTooltip;

  /// The panel is dragged by the window: these only tell it a drag began,
  /// moved and ended. The window reads the pointer itself.
  final VoidCallback? onDragStart;
  final VoidCallback? onDragUpdate;
  final VoidCallback? onDragEnd;

  @override
  State<IslandPanel> createState() => _IslandPanelState();
}

/// The labels of the island's buttons: the tooltip text, the accessible name
/// and the hint shown inline when there is no native tooltip.
abstract final class IslandLabels {
  // Getters (not constants) so the text follows the language in use; they are
  // read while building, and fall back to English without a language scope.
  static String get record => trs('meeting.island.record', 'Start taking notes');
  static String get dismiss => trs('meeting.island.dismiss', 'Dismiss');
  static String get stop =>
      trs('meeting.island.stop', 'Stop taking notes and save them');
  static String get pause => trs('meeting.island.pause', 'Pause taking notes');
  static String get resume =>
      trs('meeting.island.resume', 'Continue taking notes');
  static String get openFile =>
      trs('meeting.island.openFile', 'Open the meeting notes');
  static String get openFolder =>
      trs('meeting.island.openFolder', 'Open the folder');
  static String get hide => trs('meeting.island.hide', 'Hide');
  static String get folder =>
      trs('meeting.island.folder', 'Choose the folder for the notes');
  static String get chooseFolder =>
      trs('meeting.island.chooseFolder', 'Choose another folder...');
}

final class _IslandPanelState extends State<IslandPanel> {
  final FocusNode _focus = FocusNode(debugLabel: 'meeting island');

  /// The label of the button the pointer is on; null when it is on none.
  String? _hovered;

  /// The label shown inline in place of the usual detail text: [_hovered] once
  /// the runner said it has no native tooltip; null otherwise.
  String? _hint;

  MeetingState get _meeting => widget.meeting;

  @override
  void didUpdateWidget(IslandPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The button under the pointer may be gone (Stop was pressed): a hint left
    // behind would name a button that does not exist.
    if (oldWidget.meeting.phase != widget.meeting.phase) {
      final bool hadTooltip = _hovered != null;
      _hovered = null;
      _hint = null;
      if (hadTooltip) _hideTooltip();
    }
    // Escape closes the list, so the panel must be where the keys go.
    if (widget.pickerOpen && !oldWidget.pickerOpen) _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _setHint(String? hint) {
    if (_hint == hint) return;
    setState(() => _hint = hint);
  }

  void _hideTooltip() {
    final Future<bool> Function(String? text)? tooltip = widget.onTooltip;
    if (tooltip == null) return;
    unawaited(tooltip(null).then<void>((bool _) {}).catchError((Object _) {}));
  }

  /// The pointer entered the button named [label]: ask for a native tooltip;
  /// without one, show the label inline.
  void _enter(String label) {
    _hovered = label;
    final Future<bool> Function(String? text)? tooltip = widget.onTooltip;
    if (tooltip == null) {
      _setHint(label);
      return;
    }
    unawaited(
      tooltip(label)
          .catchError((Object _) => false)
          .then<void>((bool native) {
            if (!mounted || _hovered != label || native) return;
            _setHint(label);
          }),
    );
  }

  void _exit(String label) {
    if (_hovered != label) return;
    _hovered = null;
    if (_hint == label) _setHint(null);
    _hideTooltip();
  }

  String get _clock => formatClock(_meeting.elapsed(widget.now));

  /// What the island says in words, for assistive technology.
  String get summary => switch (_meeting.phase) {
    MeetingPhase.idle => '',
    MeetingPhase.detected => context.tr(
      'meeting.island.summary.detected',
      '{title}. {folder}',
      args: <String, Object?>{
        'title': _meeting.title,
        'folder': _meeting.shownFolder,
      },
    ),
    MeetingPhase.recording => context.tr(
      'meeting.island.summary.recording',
      '{state}, {clock}, in {folder}',
      args: <String, Object?>{
        'state': _meeting.paused
            ? context.tr('meeting.island.summary.paused', 'Note taking paused')
            : context.tr('meeting.island.summary.taking', 'Taking notes'),
        'clock': _clock,
        'folder': _meeting.shownFolder,
      },
    ) + (_meeting.message.isEmpty ? '' : '. ${_meeting.message}'),    MeetingPhase.saving => context.tr(
      'meeting.island.saving',
      'Saving the meeting notes',
    ),
    MeetingPhase.saved => context.tr(
      'meeting.island.summary.saved',
      'Meeting notes saved. {saved}',
      args: <String, Object?>{'saved': _meeting.savedLine},
    ),
    MeetingPhase.error => _errorText,
  };

  String get _errorText => _meeting.message.isEmpty
      ? context.tr('meeting.island.failed', 'The meeting note taker failed')
      : _meeting.message;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (widget.pickerOpen &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClosePicker?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // The window is exactly as big as the island, so Flutter's tooltip would be
    // clipped. The kit's tooltips stay (they name the buttons) but never show:
    // the runner shows a native one, or the label goes inline.
    return TooltipVisibility(
      visible: false,
      child: Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => widget.onDragStart?.call(),
          onPanUpdate: (_) => widget.onDragUpdate?.call(),
          onPanEnd: (_) => widget.onDragEnd?.call(),
          onPanCancel: () => widget.onDragEnd?.call(),
          child: DecoratedBox(
            // A rectangle with the app's one corner radius and no border. The
            // runners clip the window to the same shape.
            decoration: ShapeDecoration(
              // The main window's own background (the theme's scaffold colour).
              color: Theme.of(context).scaffoldBackgroundColor,
              shape: RoundedRectangleBorder(borderRadius: AppRadii.standard),
            ),
            child: Padding(
              padding: const EdgeInsets.all(IslandMetrics.padding),
              // The window changes size a moment after the content does; the
              // content never complains about the in-between frame.
              child: ClipRect(
                child: OverflowBox(
                  alignment: AlignmentDirectional.topStart,
                  minHeight: 0,
                  maxHeight: double.infinity,
                  child: _face(context),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _face(BuildContext context) => switch (_meeting.phase) {
    MeetingPhase.idle => const SizedBox.shrink(),
    MeetingPhase.detected => _detectedFace(context),
    MeetingPhase.recording => _recordingFace(context),
    MeetingPhase.saving => _savingFace(context),
    MeetingPhase.saved => _savedFace(context),
    MeetingPhase.error => _errorFace(context),
  };

  // --- buttons -------------------------------------------------------------

  /// One of the island's buttons: a flat compact kit icon button whose tooltip
  /// is [label]. While the pointer is on it the runner shows [label] in a
  /// native tooltip, or [label] is shown inline when it cannot.
  Widget _button({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
    bool destructive = false,
    Color? foregroundColor,
  }) {
    return Semantics(
      button: true,
      enabled: true,
      label: label,
      onTap: onPressed,
      excludeSemantics: true,
      child: MouseRegion(
        onEnter: (_) => _enter(label),
        onExit: (_) => _exit(label),
        child: AppIconButton(
          key: key,
          icon: icon,
          tooltip: label,
          size: AppIconButtonSize.compact,
          destructive: destructive,
          foregroundColor: foregroundColor,
          onPressed: onPressed,
        ),
      ),
    );
  }

  Widget _dismissButton(BuildContext context) => _button(
    key: const ValueKey<String>('island-dismiss'),
    icon: Icons.close_rounded,
    label: IslandLabels.dismiss,
    onPressed: () =>
        widget.onControl(const MeetingControl(MeetingControlAction.dismiss)),
  );

  Widget _recordButton(BuildContext context) => _button(
    key: const ValueKey<String>('island-record'),
    icon: Icons.mic_rounded,
    label: IslandLabels.record,
    foregroundColor: Theme.of(context).colorScheme.error,
    onPressed: () => widget.onControl(
      MeetingControl(
        MeetingControlAction.start,
        folder: _meeting.shownFolder.isEmpty ? null : _meeting.shownFolder,
      ),
    ),
  );

  /// Hide while recording is local (the recording carries on); in the saved
  /// and error states it sends `dismiss`, which makes the engine go idle and so
  /// closes the island.
  Widget _hideButton(BuildContext context, {required bool dismisses}) =>
      _button(
        key: const ValueKey<String>('island-hide'),
        icon: Icons.remove_rounded,
        label: IslandLabels.hide,
        onPressed: () => widget.onControl(
          MeetingControl(
            dismisses
                ? MeetingControlAction.dismiss
                : MeetingControlAction.hide,
          ),
        ),
      );

  // --- the states ----------------------------------------------------------

  /// The prompt, two rows 4 px apart: Dismiss in the top-left corner, the
  /// title and Record on the right; then the folder picker (with its list when
  /// open). Without a native tooltip, a hovered button's label replaces the
  /// title.
  Widget _detectedFace(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? hint = _hint;
    final String title = hint ?? _meeting.title;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: IslandMetrics.rowHeight,
          child: Row(
            children: <Widget>[
              _dismissButton(context),
              const SizedBox(width: IslandMetrics.gap),
              Expanded(
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  label: _meeting.title,
                  excludeSemantics: true,
                  child: Text(
                    title,
                    key: ValueKey<String>(
                      hint == null ? 'island-title' : 'island-hint',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: IslandMetrics.gap),
              _recordButton(context),
            ],
          ),
        ),
        const SizedBox(height: IslandMetrics.gap),
        SizedBox(
          height: IslandMetrics.rowHeight,
          // The same tooltip path as the buttons: a native tooltip, or the
          // label inline when the runner has none.
          child: MouseRegion(
            onEnter: (_) => _enter(IslandLabels.folder),
            onExit: (_) => _exit(IslandLabels.folder),
            child: _FolderField(
              meeting: _meeting,
              open: widget.pickerOpen,
              onPressed: _meeting.canChooseFolder ? widget.onTogglePicker : null,
            ),
          ),
        ),
        if (widget.pickerOpen && _meeting.canChooseFolder) ...<Widget>[
          const SizedBox(height: IslandMetrics.gap),
          SizedBox(
            height: IslandMetrics.listHeight(_meeting.folders.length),
            child: _FolderList(
              meeting: _meeting,
              onChosen: (MeetingFolder folder) => widget.onControl(
                MeetingControl(
                  MeetingControlAction.selectFolder,
                  folder: folder.path,
                ),
              ),
              onBrowse: () => widget.onControl(
                const MeetingControl(MeetingControlAction.browse),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// A calm red dot, the clock, the folder, an optional note, Stop and Hide.
  Widget _recordingFace(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String? hint = _hint;
    final String detail =
        hint ??
        (_meeting.paused
            ? (_meeting.message.isEmpty
                  ? context.tr(
                      'meeting.island.pausedNothing',
                      'Paused. Nothing is heard until you continue.',
                    )
                  : context.tr(
                      'meeting.island.pausedMessage',
                      'Paused. {message}',
                      args: <String, Object?>{'message': _meeting.message},
                    ))
            : _meeting.message);
    return SizedBox(
      height: IslandMetrics.rowHeight,
      child: Row(
        children: <Widget>[
          SizedBox.square(
            dimension: _leadSize,
            child: Center(child: _recordingDot(context, size: 10)),
          ),
          const SizedBox(width: IslandMetrics.gap),
          Expanded(
            child: Semantics(
              container: true,
              label: summary,
              excludeSemantics: true,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Text(
                        _clock,
                        key: const ValueKey<String>('island-clock'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      const SizedBox(width: IslandMetrics.gap),
                      Expanded(
                        child: Text(
                          splitFolderPath(_meeting.shownFolder).name,
                          key: const ValueKey<String>('island-folder'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (detail.isNotEmpty)
                    Text(
                      detail,
                      key: ValueKey<String>(
                        hint == null ? 'island-message' : 'island-hint',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.2,
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: IslandMetrics.gap),
          // The same kind of button as Stop: flat, compact, kit icon button.
          _button(
            key: const ValueKey<String>('island-pause'),
            icon: _meeting.paused
                ? Icons.play_arrow_rounded
                : Icons.pause_rounded,
            label: _meeting.paused ? IslandLabels.resume : IslandLabels.pause,
            onPressed: () => widget.onControl(
              MeetingControl(
                _meeting.paused
                    ? MeetingControlAction.resume
                    : MeetingControlAction.pause,
              ),
            ),
          ),
          const SizedBox(width: IslandMetrics.gap),
          _button(
            key: const ValueKey<String>('island-stop'),
            icon: Icons.stop_rounded,
            label: IslandLabels.stop,
            destructive: true,
            onPressed: () => widget.onControl(
              const MeetingControl(MeetingControlAction.stop),
            ),
          ),
          const SizedBox(width: IslandMetrics.gap),
          _hideButton(context, dismisses: false),
        ],
      ),
    );
  }

  Widget _savingFace(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return _row(
      context,
      // Reduced motion: a static glyph instead of a spinner.
      leading: AppA11y.reduceMotion(context)
          ? Icon(Icons.hourglass_top, size: 16, color: colors.primary)
          : SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                key: const ValueKey<String>('island-spinner'),
                strokeWidth: 2.2,
                color: colors.primary,
              ),
            ),
      title: context.tr('meeting.island.saving', 'Saving the meeting notes'),
    );
  }

  Widget _savedFace(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return _row(
      context,
      leading: Icon(
        Icons.check_circle_outline_rounded,
        key: const ValueKey<String>('island-saved-icon'),
        size: 20,
        color: colors.primary,
      ),
      title: context.tr('meeting.island.saved', 'Meeting notes saved'),
      subtitle: _meeting.savedLine,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // The engine opens only the file it wrote, and the folder it is in.
          if (_meeting.filePath.isNotEmpty) ...<Widget>[
            _button(
              key: const ValueKey<String>('island-open-file'),
              icon: Icons.description_outlined,
              label: IslandLabels.openFile,
              onPressed: () => widget.onControl(
                const MeetingControl(MeetingControlAction.openFile),
              ),
            ),
            const SizedBox(width: IslandMetrics.gap),
            _button(
              key: const ValueKey<String>('island-open-folder'),
              icon: Icons.folder_open_outlined,
              label: IslandLabels.openFolder,
              onPressed: () => widget.onControl(
                const MeetingControl(MeetingControlAction.openFolder),
              ),
            ),
            const SizedBox(width: IslandMetrics.gap),
          ],
          _hideButton(context, dismisses: true),
        ],
      ),
    );
  }

  Widget _errorFace(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return _row(
      context,
      leading: Icon(
        Icons.error_outline_rounded,
        key: const ValueKey<String>('island-error-icon'),
        size: 20,
        color: colors.error,
      ),
      title: _errorText,
      titleKey: const ValueKey<String>('island-message'),
      titleLines: 2,
      trailing: _hideButton(context, dismisses: true),
    );
  }

  static const double _leadSize = 20;

  /// A single row: a 20 px lead, a title with an optional second line, and an
  /// optional button, 4 px apart. The second line is the label of the button
  /// under the pointer while there is one and no native tooltip, else
  /// [subtitle].
  Widget _row(
    BuildContext context, {
    required Widget leading,
    required String title,
    String subtitle = '',
    Key titleKey = const ValueKey<String>('island-title'),
    int titleLines = 1,
    Widget? trailing,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String? hint = _hint;
    final String detail = hint ?? subtitle;
    return SizedBox(
      height: IslandMetrics.rowHeight,
      child: Row(
        children: <Widget>[
          SizedBox.square(dimension: _leadSize, child: Center(child: leading)),
          const SizedBox(width: IslandMetrics.gap),
          Expanded(
            child: Semantics(
              container: true,
              liveRegion: true,
              label: summary,
              excludeSemantics: true,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    key: titleKey,
                    // Two lines of the message fit the row, but not with a
                    // detail line under them.
                    maxLines: detail.isEmpty ? titleLines : 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                  if (detail.isNotEmpty)
                    Text(
                      detail,
                      key: ValueKey<String>(
                        hint == null ? 'island-details' : 'island-hint',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.2,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: IslandMetrics.gap),
            trailing,
          ],
        ],
      ),
    );
  }

  /// The note taking mark: a calm, steady red dot (it does not blink), or a
  /// grey outline of it while paused.
  Widget _recordingDot(BuildContext context, {required double size}) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool paused = _meeting.paused;
    return Container(
      key: ValueKey<String>(paused ? 'island-dot-paused' : 'island-dot'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: paused ? null : colors.error.withValues(alpha: 0.85),
        border: paused ? Border.all(color: colors.onSurfaceVariant, width: 1.5) : null,
        borderRadius: AppRadii.standard,
      ),
    );
  }
}

/// The folder dropdown of the prompt: a borderless field filled with
/// `surfaceContainerLowest` and the app's one corner radius. It shows the last
/// folder name in normal weight, the path above it dimmed and ellipsized, and
/// a dropdown arrow. A null [onPressed] leaves the field inert.
final class _FolderField extends StatelessWidget {
  const _FolderField({
    required this.meeting,
    required this.open,
    required this.onPressed,
  });

  final MeetingState meeting;
  final bool open;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ({String name, String parent}) parts = splitFolderPath(
      meeting.shownFolder,
    );
    return Semantics(
      button: onPressed != null,
      expanded: onPressed == null ? null : open,
      label: context.tr(
        'meeting.island.folderLabel',
        'Folder: {folder}',
        args: <String, Object?>{'folder': meeting.shownFolder},
      ),
      onTap: onPressed,
      excludeSemantics: true,
      child: Material(
        color: colors.surfaceContainerLowest,
        shape: RoundedRectangleBorder(borderRadius: AppRadii.standard),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey<String>('island-folder-field'),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: <Widget>[
                Flexible(
                  flex: 0,
                  child: Text(
                    parts.name,
                    key: const ValueKey<String>('island-folder-name'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.2),
                  ),
                ),
                if (parts.parent.isNotEmpty) ...<Widget>[
                  const SizedBox(width: IslandMetrics.gap),
                  Expanded(
                    child: Text(
                      parts.parent,
                      key: const ValueKey<String>('island-folder-parent'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        height: 1.2,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (onPressed != null) ...<Widget>[
                  const SizedBox(width: IslandMetrics.gap),
                  Icon(
                    open
                        ? Icons.arrow_drop_up_rounded
                        : Icons.arrow_drop_down_rounded,
                    key: const ValueKey<String>('island-folder-arrow'),
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The open folder list: 32 px rows 4 px apart, one per entry of `folders`
/// (the current one with a check mark, "Default" and "Temporary" tags) and a
/// last row "Choose another folder...". It is as high as
/// [IslandMetrics.listHeight] and scrolls beyond five rows.
final class _FolderList extends StatelessWidget {
  const _FolderList({
    required this.meeting,
    required this.onChosen,
    required this.onBrowse,
  });

  final MeetingState meeting;
  final ValueChanged<MeetingFolder> onChosen;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final List<MeetingFolder> folders = meeting.folders;
    return ListView.separated(
      key: const ValueKey<String>('island-folder-list'),
      padding: EdgeInsets.zero,
      primary: false,
      itemCount: folders.length + 1,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: IslandMetrics.gap),
      itemBuilder: (BuildContext context, int index) {
        if (index == folders.length) {
          return SizedBox(
            height: IslandMetrics.rowHeight,
            child: AppListRow(
              key: const ValueKey<String>('island-folder-browse'),
              dense: true,
              title: IslandLabels.chooseFolder,
              leading: Icon(
                Icons.folder_open_rounded,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
              onTap: onBrowse,
            ),
          );
        }
        final MeetingFolder folder = folders[index];
        final bool isCurrent = meeting.isCurrentFolder(folder.path);
        return SizedBox(
          height: IslandMetrics.rowHeight,
          child: AppListRow(
            key: ValueKey<String>('island-folder-option-${folder.path}'),
            dense: true,
            title: folder.path,
            selected: isCurrent,
            semanticLabel: <String>[
              folder.path,
              if (folder.isDefault)
                context.tr('meeting.island.folderDefaultSemantic', 'default'),
              if (folder.temporary)
                context.tr(
                  'meeting.island.folderTemporarySemantic',
                  'temporary',
                ),
              if (isCurrent)
                context.tr('meeting.island.folderSelected', 'selected'),
            ].join(', '),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (folder.temporary) ...<Widget>[
                  AppBadge(context.tr('meeting.island.temporary', 'Temporary')),
                  const SizedBox(width: IslandMetrics.gap),
                ],
                if (folder.isDefault) ...<Widget>[
                  AppBadge(context.tr('meeting.island.default', 'Default')),
                  const SizedBox(width: IslandMetrics.gap),
                ],
                SizedBox.square(
                  dimension: 20,
                  child: isCurrent
                      ? Icon(
                          Icons.check_rounded,
                          key: ValueKey<String>(
                            'island-folder-check-${folder.path}',
                          ),
                          size: 18,
                          color: colors.onSecondaryContainer,
                        )
                      : null,
                ),
              ],
            ),
            onTap: () => onChosen(folder),
          ),
        );
      },
    );
  }
}
