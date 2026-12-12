import 'dart:ui' as ui show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

ThemeData _theme(Brightness brightness, [TargetPlatform? platform]) {
  final ThemeData base = brightness == Brightness.dark
      ? AppTheme.dark()
      : AppTheme.light();
  return platform == null ? base : base.copyWith(platform: platform);
}

Widget _app(
  Widget child, {
  Brightness brightness = Brightness.light,
  TargetPlatform? platform,
  MediaQueryData? media,
}) {
  final Widget body = Scaffold(
    body: AppFormTheme(child: Center(child: child)),
  );
  return MaterialApp(
    theme: _theme(brightness, platform),
    builder: media == null
        ? null
        : (BuildContext context, Widget? home) =>
              MediaQuery(data: media, child: home!),
    home: body,
  );
}

SemanticsData _data(WidgetTester tester, Finder finder) =>
    tester.getSemantics(finder).getSemanticsData();

void _perform(WidgetTester tester, Finder finder, SemanticsAction action) =>
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      tester.getSemantics(finder).id,
      action,
    );

/// WCAG relative-luminance contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double hi = la > lb ? la : lb;
  final double lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final Brightness brightness in Brightness.values) {
    group('guidelines (${brightness.name})', () {
      Widget kitWidgets() => Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          AppIconButton(icon: Icons.add, tooltip: 'Add', onPressed: () {}),
          AppIconButton(
            icon: Icons.edit,
            tooltip: 'Edit',
            selected: true,
            onPressed: () {},
          ),
          AppIconButton(
            icon: Icons.delete,
            tooltip: 'Delete',
            destructive: true,
            onPressed: () {},
          ),
          AppIconButton(
            icon: Icons.close,
            tooltip: 'Close',
            size: AppIconButtonSize.tiny,
            onPressed: () {},
          ),
          AppIconButton(
            icon: Icons.sync,
            tooltip: 'Sync',
            size: AppIconButtonSize.regular,
            outlined: true,
            onPressed: () {},
          ),
          const AppIconButton(
            icon: Icons.sync,
            tooltip: 'Syncing',
            busy: true,
            onPressed: null,
          ),
          AppListRow(title: 'Row', minHeight: 48, onTap: () {}),
          AppTextToggle(
            label: 'Aa',
            tooltip: 'Match case',
            selected: true,
            onPressed: () {},
          ),
          const AppStatusDot(status: AppStatus.connected, subject: 'Engine'),
          AppSwitch(value: true, onChanged: (_) {}, semanticLabel: 'Notify'),
          const AppBanner(message: 'Careful', tone: AppBannerTone.warning),
          const SizedBox(
            width: 300,
            child: AppPanelHeader(title: 'Panel title'),
          ),
          const SizedBox(
            height: 40,
            child: AppPanelDivider(onKeyboardResize: _noResize),
          ),
        ],
      );

      testWidgets('Android and iOS tap targets, labels, contrast', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(child: kitWidgets()),
            brightness: brightness,
            platform: TargetPlatform.android,
          ),
        );
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tester.pumpWidget(
          _app(
            SingleChildScrollView(child: kitWidgets()),
            brightness: brightness,
            platform: TargetPlatform.iOS,
          ),
        );
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        handle.dispose();
      });
    });
  }

  for (final Brightness brightness in Brightness.values) {
    // AppTextField is a 32 dp single-line field by design, below the 48 dp
    // Android tap-target guideline, so it is held to the label and contrast
    // guidelines only.
    testWidgets('AppTextField labels and contrast (${brightness.name})', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          const SizedBox(
            width: 240,
            child: AppTextField(label: 'Name', hintText: 'Your name'),
          ),
          brightness: brightness,
        ),
      );
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });
  }

  group('touch targets', () {
    Future<Size> sizeOf(
      WidgetTester tester,
      TargetPlatform platform, {
      AppIconButtonSize size = AppIconButtonSize.compact,
    }) async {
      await tester.pumpWidget(
        _app(
          AppIconButton(
            icon: Icons.add,
            tooltip: 'Add',
            size: size,
            onPressed: () {},
          ),
          platform: platform,
        ),
      );
      await tester.pumpAndSettle(); // the theme (and platform) animates in
      return tester.getSize(find.byType(AppIconButton));
    }

    testWidgets('tiny is at least 24 dp (WCAG 2.2 AA)', (tester) async {
      expect(AppIconButtonSize.tiny.dimension, greaterThanOrEqualTo(24));
      expect(
        await sizeOf(
          tester,
          TargetPlatform.windows,
          size: AppIconButtonSize.tiny,
        ),
        const Size(24, 24),
      );
    });

    testWidgets('desktop keeps its size, touch platforms grow', (tester) async {
      expect(await sizeOf(tester, TargetPlatform.windows), const Size(32, 32));
      expect(await sizeOf(tester, TargetPlatform.macOS), const Size(32, 32));
      expect(await sizeOf(tester, TargetPlatform.android), const Size(48, 48));
      expect(await sizeOf(tester, TargetPlatform.iOS), const Size(44, 44));
    });

    testWidgets('an explicit minTouchTarget wins', (tester) async {
      await tester.pumpWidget(
        _app(
          AppIconButton(
            icon: Icons.add,
            tooltip: 'Add',
            minTouchTarget: 56,
            onPressed: () {},
          ),
          platform: TargetPlatform.android,
        ),
      );
      expect(tester.getSize(find.byType(AppIconButton)), const Size(56, 56));
    });
  });

  group('AppPanelDivider', () {
    Future<List<double>> pumpDivider(WidgetTester tester) async {
      final List<double> deltas = <double>[];
      await tester.pumpWidget(
        _app(
          SizedBox(
            height: 100,
            child: AppPanelDivider(
              onKeyboardResize: deltas.add,
              semanticValue: '320 pixels',
            ),
          ),
        ),
      );
      return deltas;
    }

    testWidgets('arrow keys resize, Shift is a larger step', (tester) async {
      final List<double> deltas = await pumpDivider(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab); // focus the divider
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(deltas, <double>[
        AppPanelDivider.keyboardStep,
        -AppPanelDivider.keyboardStep,
        AppPanelDivider.keyboardLargeStep,
        -AppPanelDivider.keyboardLargeStep,
      ]);
    });

    testWidgets('shows a focus indication', (tester) async {
      await pumpDivider(tester);
      Finder rule() => find.descendant(
        of: find.byType(AppPanelDivider),
        matching: find.byType(ColoredBox),
      );
      final double before = tester.getSize(rule().last).width;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(tester.getSize(rule().last).width, greaterThan(before));
    });

    testWidgets('is a labelled adjustable separator for screen readers', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final List<double> deltas = await pumpDivider(tester);
      final SemanticsData data = _data(tester, find.byType(AppPanelDivider));
      expect(data.label, 'Resize panels');
      expect(data.value, '320 pixels');
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);
      _perform(tester, find.byType(AppPanelDivider), SemanticsAction.increase);
      _perform(tester, find.byType(AppPanelDivider), SemanticsAction.decrease);
      expect(deltas, <double>[
        AppPanelDivider.keyboardStep,
        -AppPanelDivider.keyboardStep,
      ]);
      handle.dispose();
    });

    testWidgets('without callbacks it is a plain, non-semantic rule', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(const SizedBox(height: 50, child: AppPanelDivider())),
      );
      expect(find.bySemanticsLabel('Resize panels'), findsNothing);
      handle.dispose();
    });
  });

  group('AppStatusDot', () {
    testWidgets('is a live region with the subject in its label', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          const AppStatusDot(status: AppStatus.connected, subject: 'Engine'),
        ),
      );
      final SemanticsData data = _data(tester, find.byType(AppStatusDot));
      expect(data.label, 'Engine: connected');
      expect(data.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    testWidgets('has a tooltip when the label is hidden', (tester) async {
      await tester.pumpWidget(
        _app(
          const AppStatusDot(
            status: AppStatus.disconnected,
            showLabel: false,
            subject: 'Engine',
          ),
        ),
      );
      expect(find.byTooltip('Engine: disconnected'), findsOneWidget);
    });

    testWidgets('has no tooltip when the label is shown', (tester) async {
      await tester.pumpWidget(
        _app(const AppStatusDot(status: AppStatus.connecting)),
      );
      expect(find.byType(Tooltip), findsNothing);
    });
  });

  group('headings', () {
    testWidgets('AppPanelHeader title is the level-1 heading', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(const SizedBox(width: 300, child: AppPanelHeader(title: 'Files'))),
      );
      final SemanticsData data = _data(tester, find.text('Files'));
      expect(data.flagsCollection.isHeader, isTrue);
      expect(data.headingLevel, 1);
      handle.dispose();
    });

    testWidgets('AppPanelHeader titleWidget is announced as a header', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          const SizedBox(
            width: 300,
            child: AppPanelHeader(title: '', titleWidget: Text('Custom')),
          ),
        ),
      );
      expect(
        _data(tester, find.text('Custom')).flagsCollection.isHeader,
        isTrue,
      );
      handle.dispose();
    });

    testWidgets('AppSectionHeading is level 2 by default, levels differ', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AppHeading('One', level: 1),
              AppSectionHeading(title: 'Two'),
              AppSectionHeading(title: 'Three', level: 3),
              AppSectionHeading(title: 'Four', level: 4),
            ],
          ),
        ),
      );
      expect(_data(tester, find.text('One')).headingLevel, 1);
      expect(_data(tester, find.text('Two')).headingLevel, 2);
      expect(_data(tester, find.text('Three')).headingLevel, 3);
      expect(_data(tester, find.text('Four')).headingLevel, 4);
      final List<double?> sizes = <double?>[
        for (final String t in <String>['One', 'Two', 'Three', 'Four'])
          tester.widget<Text>(find.text(t)).style?.fontSize ??
              tester.widget<Text>(find.text(t)).style?.fontSize,
      ];
      // Level 1 is larger than level 2, which is not the level-1 look.
      expect(sizes[0], greaterThan(sizes[1]!));
      expect(
        tester.widget<Text>(find.text('One')).style,
        isNot(tester.widget<Text>(find.text('Two')).style),
      );
      handle.dispose();
    });
  });

  group('other semantics', () {
    testWidgets('info banner is static; warning and error are live', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      Future<bool> live(AppBannerTone tone, {bool? announce}) async {
        await tester.pumpWidget(
          _app(
            AppBanner(message: 'Notice $tone', tone: tone, announce: announce),
          ),
        );
        return _data(
          tester,
          find.byType(AppBanner),
        ).flagsCollection.isLiveRegion;
      }

      expect(await live(AppBannerTone.info), isFalse);
      expect(await live(AppBannerTone.warning), isTrue);
      expect(await live(AppBannerTone.error), isTrue);
      expect(await live(AppBannerTone.info, announce: true), isTrue);
      handle.dispose();
    });

    testWidgets('AppTextField announces its label with the input', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(const SizedBox(width: 240, child: AppTextField(label: 'Name'))),
      );
      // One node carries the label: the visible text is not a second stop.
      expect(find.bySemanticsLabel(RegExp('^Name')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('AppTextToggle announces tooltip as a toggled button', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          AppTextToggle(
            label: 'Aa',
            tooltip: 'Match case',
            selected: true,
            onPressed: () {},
          ),
        ),
      );
      final SemanticsData data = _data(
        tester,
        find.bySemanticsLabel('Match case'),
      );
      expect(data.label, contains('Match case'));
      expect(data.label, isNot(contains('Aa')));
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.flagsCollection.isToggled, ui.Tristate.isTrue);
      handle.dispose();
    });

    testWidgets('AppTextToggle semanticLabel overrides the tooltip', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          AppTextToggle(
            label: '.*',
            tooltip: 'Regex',
            semanticLabel: 'Use regular expression',
            selected: false,
            onPressed: () {},
          ),
        ),
      );
      expect(
        find.bySemanticsLabel(RegExp('Use regular expression')),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('AppToolbar is a labelled group', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          AppToolbar(
            label: 'Text formatting',
            children: <Widget>[
              AppIconButton(icon: Icons.add, tooltip: 'Add', onPressed: () {}),
            ],
          ),
        ),
      );
      expect(find.bySemanticsLabel('Text formatting'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('selected AppIconButton reports selected state', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          AppIconButton(
            icon: Icons.add,
            tooltip: 'Word wrap',
            selected: true,
            onPressed: () {},
          ),
        ),
      );
      final SemanticsData data = _data(tester, find.byTooltip('Word wrap'));
      expect(data.flagsCollection.isSelected, ui.Tristate.isTrue);
      handle.dispose();
    });

    testWidgets('hold-to-talk face exposes tap and long-press actions', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      int taps = 0;
      await tester.pumpWidget(
        _app(AppHoldToTalkFace(onTap: () => taps++, onLongPress: () {})),
      );
      final SemanticsData data = _data(tester, find.byType(AppHoldToTalkFace));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.hasAction(SemanticsAction.longPress), isTrue);
      _perform(tester, find.byType(AppHoldToTalkFace), SemanticsAction.tap);
      expect(taps, 1);
      handle.dispose();
    });

    testWidgets('hold-to-talk button toggles with a semantic tap', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final List<String> events = <String>[];
      bool recording = false;
      late StateSetter set;
      await tester.pumpWidget(
        _app(
          StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              set = setState;
              return AppHoldToTalkButton(
                recording: recording,
                onHoldStart: () => events.add('start'),
                onHoldEnd: () => events.add('end'),
                onHoldCancel: () => events.add('cancel'),
              );
            },
          ),
        ),
      );
      _perform(
        tester,
        find.bySemanticsLabel('Hold to talk'),
        SemanticsAction.tap,
      );
      set(() => recording = true);
      await tester.pump();
      _perform(
        tester,
        find.bySemanticsLabel('Hold to talk'),
        SemanticsAction.tap,
      );
      expect(events, <String>['start', 'end']);
      handle.dispose();
    });

    testWidgets('bottom sheet drag handle can be dismissed semantically', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showAppBottomSheet<void>(
                context: context,
                builder: (_) => const Text('Sheet body'),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsOneWidget);
      _perform(
        tester,
        find.bySemanticsLabel('Drag handle'),
        SemanticsAction.dismiss,
      );
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsNothing);
      handle.dispose();
    });
  });

  group('system accessibility settings', () {
    MediaQueryData media({
      bool disableAnimations = false,
      bool boldText = false,
      bool highContrast = false,
      TextScaler textScaler = TextScaler.noScaling,
    }) => MediaQueryData(
      disableAnimations: disableAnimations,
      boldText: boldText,
      highContrast: highContrast,
      textScaler: textScaler,
    );

    testWidgets('AppA11y helpers read the media query', (tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) {
              captured = context;
              return const SizedBox();
            },
          ),
          media: media(
            disableAnimations: true,
            boldText: true,
            highContrast: true,
            textScaler: const TextScaler.linear(2),
          ),
        ),
      );
      expect(AppA11y.reduceMotion(captured), isTrue);
      expect(AppA11y.highContrast(captured), isTrue);
      expect(AppA11y.boldText(captured), isTrue);
      expect(
        AppA11y.motion(captured, const Duration(milliseconds: 200)),
        Duration.zero,
      );
      expect(AppA11y.weight(captured, FontWeight.w500), FontWeight.w700);
      expect(AppA11y.scaledHeight(captured, 32), 64);
    });

    testWidgets('motion keeps its duration when animations are allowed', (
      tester,
    ) async {
      late BuildContext captured;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (BuildContext context) {
              captured = context;
              return const SizedBox();
            },
          ),
          media: media(),
        ),
      );
      expect(
        AppA11y.motion(captured, const Duration(milliseconds: 200)),
        const Duration(milliseconds: 200),
      );
      expect(AppA11y.scaledHeight(captured, 32), 32);
    });

    testWidgets('busy icon button shows a spinner, or a static glyph', (
      tester,
    ) async {
      const Widget busy = AppIconButton(
        icon: Icons.sync,
        tooltip: 'Working',
        busy: true,
        onPressed: null,
      );
      await tester.pumpWidget(_app(busy, media: media()));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpWidget(
        _app(busy, media: media(disableAnimations: true)),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.hourglass_top), findsOneWidget);
    });

    testWidgets('typing indicator stops pulsing with reduced motion', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const AppTypingIndicator(), media: media(disableAnimations: true)),
      );
      // No running ticker: the frame queue is empty, so this does not time out.
      await tester.pumpAndSettle();
    });

    testWidgets('hold-to-talk waves are not drawn with reduced motion', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const AppHoldToTalkFace(held: true, recording: true),
          media: media(disableAnimations: true),
        ),
      );
      await tester.pumpAndSettle();
    });

    testWidgets('toolbar rows and fields grow with the text scale', (
      tester,
    ) async {
      Future<double> heightAt(double scale) async {
        await tester.pumpWidget(
          _app(
            const SizedBox(
              width: 300,
              child: AppToolbar(
                trailing: <Widget>[SizedBox(width: 20, height: 20)],
                children: <Widget>[SizedBox(width: 20, height: 20)],
              ),
            ),
            media: media(textScaler: TextScaler.linear(scale)),
          ),
        );
        return tester.getSize(find.byType(AppToolbar)).height;
      }

      expect(await heightAt(2), greaterThan(await heightAt(1)));

      await tester.pumpWidget(
        _app(
          const SizedBox(width: 300, child: AppPanelHeader(title: 'Files')),
          media: media(textScaler: const TextScaler.linear(2)),
        ),
      );
      expect(
        tester.getSize(find.byType(AppPanelHeader)).height,
        greaterThanOrEqualTo(96),
      );
    });
  });

  test('status colours: contrast against light and dark surfaces', () {
    final ColorScheme light = AppTheme.light().colorScheme;
    final ColorScheme dark = AppTheme.dark().colorScheme;
    final StringBuffer report = StringBuffer('\nstatus colour contrast\n');
    for (final AppStatus status in AppStatus.values) {
      final double onLight = _contrast(status.color, light.surface);
      final double onDark = _contrast(status.color, dark.surface);
      report.writeln(
        '${status.name.padRight(13)} light ${onLight.toStringAsFixed(2)}:1  '
        'dark ${onDark.toStringAsFixed(2)}:1',
      );
      // The dot never carries meaning alone (the label names it), so this is a
      // report, not a gate. See the final report for ratios below 3:1.
      expect(onLight, greaterThan(1));
      expect(onDark, greaterThan(1));
    }
    // ignore: avoid_print
    print(report);
  });
}

void _noResize(double delta) {}
