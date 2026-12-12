import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/editor/presentation/cursor_announcer.dart';
import 'package:unified_app/features/editor/presentation/file_tab_button.dart';
import 'package:unified_app/features/editor/presentation/find_bar.dart';
import 'package:unified_app/features/editor/presentation/find_model.dart';
import 'package:unified_app/features/editor/presentation/markdown/markdown_preview.dart';

Widget _host(Widget child) => MaterialApp(
  theme: AppTheme.light(),
  home: Scaffold(body: Center(child: child)),
);

/// Every semantics node in the tree under [root] as flat data.
Iterable<SemanticsNode> _nodes(SemanticsNode root) sync* {
  yield root;
  final List<SemanticsNode> children = <SemanticsNode>[];
  root.visitChildren((SemanticsNode child) {
    children.add(child);
    return true;
  });
  for (final SemanticsNode child in children) {
    yield* _nodes(child);
  }
}

/// The editor is a desktop surface: test it with desktop sizing, not the
/// Android touch targets that flutter_test assumes by default.
void desktopTest(
  String name,
  Future<void> Function(WidgetTester tester) body,
) => testWidgets(name, (WidgetTester tester) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await body(tester);
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
});

void main() {
  // The editor is a desktop surface: test with desktop sizing, not the
  // Android touch targets that flutter_test assumes by default.
  group('caret position', () {
    test('counts lines and columns from 1', () {
      expect(describeCaret('ab\ncde\nf', 0), 'Line 1, column 1 of 3 lines');
      expect(describeCaret('ab\ncde\nf', 5), 'Line 2, column 3 of 3 lines');
      expect(describeCaret('x', 1), 'Line 1, column 2 of 1 line');
    });
  });

  group('file tab', () {
    Future<void> pumpTab(
      WidgetTester tester, {
      bool dirty = false,
      bool warning = false,
      bool selected = true,
    }) => tester.pumpWidget(
      _host(
        FileTabButton(
          label: 'main.dart',
          selected: selected,
          dirty: dirty,
          warning: warning,
          onTap: () {},
          onClose: () {},
        ),
      ),
    );

    desktopTest('is a selected button named after the file', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpTab(tester);
      final SemanticsNode node = tester.getSemantics(
        find.bySemanticsLabel('main.dart'),
      );
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isSelected, Tristate.isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });

    desktopTest('says when the file has unsaved changes', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpTab(tester, dirty: true);
      expect(find.bySemanticsLabel('main.dart, unsaved changes'), findsOne);
      handle.dispose();
    });

    desktopTest('says when the file no longer matches the disk', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpTab(tester, dirty: true, warning: true, selected: false);
      expect(
        find.bySemanticsLabel(
          'main.dart, unsaved changes, file no longer matches the disk',
        ),
        findsOne,
      );
      handle.dispose();
    });

    desktopTest('meets the tap target and contrast guidelines', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpTab(tester, dirty: true);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });

  group('find bar', () {
    Future<FindModel> pumpBar(WidgetTester tester) async {
      final FindModel model = FindModel();
      addTearDown(model.dispose);
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        _host(
          EditorFindBar(
            model: model,
            queryFocus: focus,
            textProvider: () => 'a model of a model',
            anchorProvider: () => 0,
            onJump: (_) {},
            onReplace: () {},
            onReplaceAll: () {},
            onClose: () {},
          ),
        ),
      );
      return model;
    }

    desktopTest('names its toggles and reports their state', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final FindModel model = await pumpBar(tester);
      for (final String name in <String>[
        'Match case',
        'Whole word',
        'Use regular expression',
      ]) {
        expect(find.bySemanticsLabel(name), findsOne, reason: name);
      }
      final SemanticsNode before = tester.getSemantics(
        find.bySemanticsLabel('Match case'),
      );
      expect(before.flagsCollection.isToggled, Tristate.isFalse);
      model.configure(
        caseSensitive: true,
        text: 'a model of a model',
        anchor: 0,
      );
      await tester.pump();
      final SemanticsNode after = tester.getSemantics(
        find.bySemanticsLabel('Match case'),
      );
      expect(after.flagsCollection.isToggled, Tristate.isTrue);
      handle.dispose();
    });

    desktopTest('labels the find field', (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpBar(tester);
      expect(find.bySemanticsLabel(RegExp('^Find')), findsWidgets);
      handle.dispose();
    });

    desktopTest('speaks the match count once typing settles', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final List<String> spoken = <String>[];
      tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (
            dynamic message,
          ) async {
            if (message is Map && message['type'] == 'announce') {
              spoken.add((message['data'] as Map)['message'] as String);
            }
            return null;
          });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              null,
            ),
      );
      await pumpBar(tester);
      final Finder field = find.descendant(
        of: find.byType(AppTextField).first,
        matching: find.byType(EditableText),
      );
      await tester.enterText(field, 'm');
      await tester.enterText(field, 'mo');
      await tester.enterText(field, 'model');
      await tester.pump(const Duration(milliseconds: 100));
      expect(spoken, isEmpty, reason: 'debounced while typing');
      await tester.pump(const Duration(milliseconds: 500));
      expect(spoken, <String>['Match 1 of 2']);
      await tester.enterText(field, 'zzz');
      await tester.pump(const Duration(milliseconds: 500));
      expect(spoken.last, 'No results');
      handle.dispose();
    });

    desktopTest('meets the labeled tap target guideline', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpBar(tester);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });

  group('markdown preview', () {
    const String source = '''
# Title

## Sub *heading*

Text with a [web link](https://example.com/x) and ![a cat](cat.png).

- [x] done item
- [ ] open item

> quoted words

```dart
/// The editor is a desktop surface: test it with desktop sizing, not the
/// Android touch targets that flutter_test assumes by default.
void desktopTest(
  String name,
  Future<void> Function(WidgetTester tester) body,
) => testWidgets(name, (WidgetTester tester) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await body(tester);
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
});

void main() {}
```

| Name | Qty |
| ---- | --- |
| Tea  | 2   |
| Milk | 1   |
''';

    Future<void> pumpPreview(WidgetTester tester, {List<Uri>? opened}) async {
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: 600,
            height: 2400,
            child: MarkdownPreview(
              text: source,
              launcher: (Uri uri) async {
                opened?.add(uri);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.pump();
    }

    desktopTest('headings are headers with their level', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpPreview(tester);
      final SemanticsNode root = tester.getSemantics(find.byType(Scaffold));
      final Map<String, int> headings = <String, int>{
        for (final SemanticsNode node in _nodes(root))
          if (node.flagsCollection.isHeader && node.headingLevel > 0)
            node.label.trim(): node.headingLevel,
      };
      expect(headings['Title'], 1);
      expect(headings['Sub heading'], 2);
      handle.dispose();
    });

    desktopTest('links are focusable, announced as links and open on Enter', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final List<Uri> opened = <Uri>[];
      await pumpPreview(tester, opened: opened);
      final SemanticsNode link = tester.getSemantics(
        find.bySemanticsLabel('Link: web link'),
      );
      expect(link.flagsCollection.isLink, isTrue);
      expect(link.linkUrl, Uri.parse('https://example.com/x'));
      // The first Tab stop is the selectable text; the next is the link.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(opened, <Uri>[Uri.parse('https://example.com/x')]);
      handle.dispose();
    });

    desktopTest('images, tasks, quotes, code and tables are described', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpPreview(tester);
      expect(find.bySemanticsLabel('Image: a cat'), findsOne);
      final SemanticsNode done = tester.getSemantics(
        find.bySemanticsLabel('done item'),
      );
      expect(done.flagsCollection.isChecked, CheckedState.isTrue);
      final SemanticsNode open = tester.getSemantics(
        find.bySemanticsLabel('open item'),
      );
      expect(open.flagsCollection.isChecked, CheckedState.isFalse);
      expect(find.bySemanticsLabel(RegExp('^Quote')), findsOne);
      expect(find.bySemanticsLabel(RegExp('^Code block, dart')), findsOne);
      final List<String> labels = <String>[
        for (final SemanticsNode n in _nodes(
          tester.getSemantics(find.byType(Scaffold)),
        ))
          n.label,
      ];
      expect(labels, contains('Table, 3 rows, 2 columns'));
      handle.dispose();
    });

    desktopTest('meets the labeled tap target guideline', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pumpPreview(tester);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });
}
