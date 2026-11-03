import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

const List<AppPickerOption<String>> _models = <AppPickerOption<String>>[
  AppPickerOption<String>(
    value: 'gpt-4.1',
    title: 'GPT-4.1',
    subtitle: 'gpt-4.1  ·  128K context',
    icons: <AppPickerIcon>[
      AppPickerIcon(Icons.image_outlined, 'Images'),
      AppPickerIcon(Icons.description_outlined, 'Documents'),
    ],
  ),
  AppPickerOption<String>(
    value: 'whisper-1',
    title: 'Whisper',
    subtitle: 'whisper-1',
    icons: <AppPickerIcon>[AppPickerIcon(Icons.mic_none, 'Audio')],
  ),
  AppPickerOption<String>(
    value: 'claude-sonnet-4',
    title: 'Claude Sonnet 4',
    subtitle: 'claude-sonnet-4',
    searchText: 'anthropic',
  ),
];

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: AppFormTheme(child: child)),
);

void main() {
  group('AppPickerOption.matches', () {
    test('needs every word and ignores case', () {
      final AppPickerOption<String> option = _models.first;
      expect(option.matches('gpt'), isTrue);
      expect(option.matches('GPT 128k'), isTrue);
      expect(option.matches('gpt claude'), isFalse);
      expect(option.matches('   '), isTrue);
    });

    test('also searches the extra text', () {
      expect(_models.last.matches('anthropic'), isTrue);
      expect(_models.first.matches('anthropic'), isFalse);
    });
  });

  group('AppOptionPicker', () {
    testWidgets('lists the options with their badges and filters by search', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          AppOptionPicker<String>(
            options: _models,
            onSelected: (String _) {},
            searchHint: 'Search models',
          ),
        ),
      );
      expect(find.text('GPT-4.1'), findsOneWidget);
      expect(find.text('Whisper'), findsOneWidget);
      // Inputs are icons named by a tooltip, not text.
      expect(find.text('Images'), findsNothing);
      expect(find.byTooltip('Images'), findsOneWidget);
      expect(find.byIcon(Icons.image_outlined), findsOneWidget);
      expect(find.byTooltip('Audio'), findsOneWidget);
      // Three option icons plus the search field's magnifier; Claude has none.
      expect(find.byType(Icon), findsNWidgets(4));
      expect(find.text('Search models'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'whis');
      await tester.pump();
      expect(find.text('Whisper'), findsOneWidget);
      expect(find.text('GPT-4.1'), findsNothing);
      await tester.enterText(find.byType(TextFormField), 'zzz');
      await tester.pump();
      expect(find.text('Nothing matches that search.'), findsOneWidget);
    });

    testWidgets('tapping a row reports its value', (tester) async {
      String? picked;
      await tester.pumpWidget(
        _host(
          AppOptionPicker<String>(
            options: _models,
            onSelected: (String value) => picked = value,
          ),
        ),
      );
      await tester.tap(find.text('Claude Sonnet 4'));
      expect(picked, 'claude-sonnet-4');
    });

    testWidgets('marks the current value as selected', (tester) async {
      await tester.pumpWidget(
        _host(
          AppOptionPicker<String>(
            options: _models,
            selected: 'whisper-1',
            onSelected: (String _) {},
          ),
        ),
      );
      final List<AppListRow> rows = tester
          .widgetList<AppListRow>(find.byType(AppListRow))
          .toList();
      expect(rows.map((AppListRow row) => row.selected), <bool>[
        false,
        true,
        false,
      ]);
    });

    testWidgets('an empty list shows the message and no search box', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          AppOptionPicker<String>(
            options: const <AppPickerOption<String>>[],
            emptyMessage: 'This provider lists no models.',
            onSelected: (String _) {},
          ),
        ),
      );
      expect(find.text('This provider lists no models.'), findsOneWidget);
      expect(find.byType(AppSearchField), findsNothing);
    });

    testWidgets('rows with wrapping subtitles and many badges never overflow, '
        'even with large text', (tester) async {
      const List<AppPickerOption<String>> awkward = <AppPickerOption<String>>[
        AppPickerOption<String>(
          value: 'a',
          title: 'A model with a rather long display name that keeps going',
          subtitle:
              'a-very-long-provider-model-identifier-that-wraps-onto-a-second-'
              'line-because-it-does-not-fit-in-the-row  ·  1M context',
          icons: <AppPickerIcon>[
            AppPickerIcon(Icons.image_outlined, 'Images'),
            AppPickerIcon(Icons.mic_none, 'Audio'),
            AppPickerIcon(Icons.videocam_outlined, 'Video'),
            AppPickerIcon(Icons.description_outlined, 'Documents'),
          ],
        ),
      ];
      for (final double scale in <double>[1, 1.5, 2]) {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                body: AppFormTheme(
                  child: SizedBox(
                    width: 380,
                    child: AppOptionPicker<String>(
                      options: awkward,
                      onSelected: (String _) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: 'text scale $scale');
      }
    });

    testWidgets('a long list scrolls inside its height', (tester) async {
      final List<AppPickerOption<int>> many = <AppPickerOption<int>>[
        for (int i = 0; i < 200; i++)
          AppPickerOption<int>(value: i, title: 'Model $i'),
      ];
      await tester.pumpWidget(
        _host(
          AppOptionPicker<int>(
            options: many,
            maxHeight: 200,
            onSelected: (int _) {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Model 199'), findsNothing);
      await tester.dragUntilVisible(
        find.text('Model 199'),
        find.byType(ListView),
        const Offset(0, -300),
      );
      expect(find.text('Model 199'), findsOneWidget);
    });
  });

  group('showAppOptionPicker', () {
    testWidgets('returns the tapped value and null when cancelled', (
      tester,
    ) async {
      String? result = 'unset';
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async => result = await showAppOptionPicker<String>(
                context: context,
                title: 'Choose a model',
                options: _models,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a model'), findsOneWidget);
      await tester.tap(find.text('GPT-4.1'));
      await tester.pumpAndSettle();
      expect(result, 'gpt-4.1');

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    });
  });
}
