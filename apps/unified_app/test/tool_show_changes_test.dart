import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';
import 'package:unified_app/features/chat/presentation/tool_activity_tile.dart';
import 'package:unified_app/features/editor/controller/editor_document_store.dart';
import 'package:unified_app/features/editor/controller/editor_draft.dart';
import 'package:unified_app/features/editor/controller/editor_tab.dart';
import 'package:unified_app/features/editor/controller/file_gateway.dart';
import 'package:unified_app/features/editor/controller/text_file_types.dart';
import 'package:unified_app/features/editor/presentation/workspace_file_editor.dart';
import 'package:unified_app/features/editor/controller/workspace_paths.dart';
import 'package:unified_app/features/editor/presentation/recorded_changes_view.dart';

final class _Gateway implements FileGateway {
  final Map<String, String> files = <String, String>{};

  @override
  bool get isAvailable => true;

  @override
  Future<FileSnapshot> readText(String ws, int root, String path) async {
    final String? text = files[path];
    if (text == null) throw const FileMissingException();
    return FileSnapshot(text: text, version: 'v1');
  }

  @override
  Future<PreviewSnapshot> readPreview(String ws, int root, String path) =>
      throw UnimplementedError();

  @override
  Future<String?> write(
    String ws,
    int root,
    String path,
    String content, {
    String? expectedVersion,
  }) async => 'v2';

  @override
  Future<String?> create(String ws, int root, String path, String content) async =>
      'v1';

  @override
  Future<String> currentVersion(String ws, int root, String path) async => 'v1';
}

final class _Drafts implements DraftStore {
  @override
  Future<Map<String, EditorDraft>> loadAll(String ws) async =>
      <String, EditorDraft>{};
  @override
  Future<void> save(String ws, EditorDraft draft) async {}
  @override
  Future<void> remove(String ws, String key) async {}
  @override
  Future<void> removeAll(String ws) async {}
}

const String _diff = '@@ -1,2 +1,2 @@\n keep\n-old\n+new';

ToolCallInfo _record({
  String tool = 'write_filesystem_file',
  String path = r'C:\work\notes.md',
  bool withChanges = true,
  String status = 'completed',
}) => ToolCallInfo.tryParseRecord(
  jsonEncode(<String, dynamic>{
    'v': 2,
    'toolCallId': 'c1',
    'toolName': tool,
    'title': 'write filesystem file: $path',
    'kind': 'edit',
    'status': status,
    'input': <String, dynamic>{'path': path, 'content': 'keep\nnew'},
    'output': <String, dynamic>{'status': 'written'},
    if (withChanges)
      'changes': <String, dynamic>{
        'path': path,
        'op': 'modified',
        'diff': _diff,
        'added': 1,
        'removed': 1,
        'truncated': false,
      },
  }),
  id: 'm1',
)!;

Widget _host(
  ToolCallInfo call, {
  Future<bool> Function(FileChange change)? onShow,
  Brightness brightness = Brightness.light,
}) => MaterialApp(
  theme: ThemeData(brightness: brightness),
  home: Scaffold(
    body: AppFormTheme(
      child: SingleChildScrollView(
        child: ToolActivityTile(call: call, onShowChanges: onShow),
      ),
    ),
  ),
);

final Finder _button = find.byKey(const ValueKey<String>('tool-show-changes'));

void main() {
  group('ToolCallInfo changes', () {
    test('records and frames carry the recorded change', () {
      final ToolCallInfo call = _record();
      expect(call.changes?.op, 'modified');
      expect(call.changes?.added, 1);
      expect(call.isFileEdit, isTrue);
      expect(call.editedPath, r'C:\work\notes.md');
      final ToolCallInfo? frame = ToolCallInfo.tryParseFrame(<String, dynamic>{
        'tool_call_id': 'x',
        'tool_name': 'create_filesystem_file',
        'status': 'completed',
        'changes': <String, dynamic>{
          'path': '/a.txt',
          'op': 'created',
          'diff': '@@ -0,0 +1 @@\n+a',
        },
      });
      expect(frame?.changes?.isCreated, isTrue);
    });

    test('an older record of a file tool is an edit without changes', () {
      final ToolCallInfo call = _record(withChanges: false);
      expect(call.changes, isNull);
      expect(call.isFileEdit, isTrue);
      expect(_record(tool: 'read_filesystem_file', withChanges: false).isFileEdit, isFalse);
    });
  });

  group('isTextFilePath', () {
    test('code, markdown, config and extensionless files are text', () {
      for (final String path in <String>[
        'a.dart', 'b.md', 'c.txt', 'd.json', 'e.yaml', 'f.toml', 'Makefile',
        r'C:\x\.gitignore', 'g.py', 'h.ini',
      ]) {
        expect(isTextFilePath(path), isTrue, reason: path);
      }
    });

    test('images, CAD, documents and archives are not', () {
      for (final String path in <String>[
        'a.png', 'b.DWG', 'c.step', 'd.stl', 'e.pdf', 'f.docx', 'g.zip',
        'h.exe', 'i.svg', 'j.sqlite',
      ]) {
        expect(isTextFilePath(path), isFalse, reason: path);
      }
    });
  });

  group('workspaceReferenceForPath', () {
    test('finds the root and relative path, ignoring case on Windows', () {
      final WorkspaceFileReference? ref = workspaceReferenceForPath(
        r'c:\Work\docs\notes.md',
        <String>[r'D:\other', r'C:\work'],
      );
      expect(ref?.rootIndex, 1);
      expect(ref?.path, 'docs/notes.md');
      expect(
        workspaceReferenceForPath('/srv/x/a.txt', <String>['/srv/x'])?.path,
        'a.txt',
      );
      expect(workspaceReferenceForPath(r'E:\elsewhere\a.txt', <String>[r'C:\work']), isNull);
    });
  });

  group('ToolActivityTile show changes', () {
    testWidgets('a text file edit shows the button before the chevron', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_record()));
      expect(_button, findsOneWidget);
      expect(find.byTooltip('Show changes'), findsOneWidget);
      final double button = tester.getCenter(_button).dx;
      final double chevron = tester.getCenter(find.byIcon(Icons.expand_more)).dx;
      expect(button, lessThan(chevron));
      final double title = tester
          .getCenter(find.textContaining('write filesystem file'))
          .dx;
      expect(button, greaterThan(title));
    });

    testWidgets('no button for images, binaries or tools that do not edit', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_record(path: r'C:\work\photo.png')));
      expect(_button, findsNothing);
      await tester.pumpWidget(_host(_record(path: r'C:\work\part.dwg')));
      expect(_button, findsNothing);
      await tester.pumpWidget(
        _host(_record(tool: 'read_filesystem_file', withChanges: false)),
      );
      expect(_button, findsNothing);
      await tester.pumpWidget(
        _host(_record(withChanges: false, status: 'failed')),
      );
      expect(_button, findsNothing);
    });

    testWidgets('without recorded changes the button is disabled and says so', (
      tester,
    ) async {
      await tester.pumpWidget(_host(_record(withChanges: false)));
      expect(_button, findsOneWidget);
      expect(find.byTooltip('Changes were not recorded'), findsOneWidget);
      final IconButton icon = tester.widget<IconButton>(
        find.descendant(of: _button, matching: find.byType(IconButton)),
      );
      expect(icon.onPressed, isNull);
    });

    testWidgets('tapping it asks to open the file and show the change', (
      tester,
    ) async {
      FileChange? shown;
      await tester.pumpWidget(
        _host(
          _record(),
          onShow: (FileChange change) async {
            shown = change;
            return true;
          },
        ),
      );
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(shown?.path, r'C:\work\notes.md');
      expect(shown?.diff, _diff);
      expect(find.byType(AppDiffView), findsNothing); // shown in the editor
      expect(find.text('details'), findsNothing);
    });

    testWidgets('when the editor cannot open it, a dialog shows the change', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(_record(), onShow: (FileChange change) async => false),
      );
      await tester.tap(_button);
      await tester.pumpAndSettle();
      expect(find.byType(AppDiffView), findsOneWidget);
      expect(find.text('notes.md'), findsOneWidget);
      await tester.tap(find.byTooltip('Close changes'));
      await tester.pumpAndSettle();
      expect(find.byType(AppDiffView), findsNothing);
    });

    testWidgets('the button is announced by its label', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(_record()));
      expect(
        tester.getSemantics(find.byIcon(Icons.difference_outlined)),
        matchesSemantics(
          tooltip: 'Show changes',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasSelectedState: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });
  });

  group('editor', () {
    testWidgets('shows the recorded change over the tab, then the file again', (
      tester,
    ) async {
      final _Gateway gateway = _Gateway()..files['notes.md'] = 'keep\nnew\nlater edit\n';
      final EditorDocumentStore store = EditorDocumentStore(
        gateway: gateway,
        drafts: _Drafts(),
      );
      addTearDown(store.dispose);
      await tester.runAsync(() async {
        await store.switchWorkspace('w');
        await store.open(0, 'notes.md');
      });
      final EditorTab tab = store.active!;
      store.showChanges(tab, _record().changes!);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: WorkspaceFileEditor.forStore(store: store)),
        ),
      );
      await tester.pump();
      expect(find.byType(AppDiffView), findsOneWidget);
      // The recorded change, not the file as it is now.
      expect(find.text('later edit'), findsNothing);
      expect(find.text('old'), findsOneWidget);
      await tester.tap(find.byTooltip('Close changes and return to the file'));
      await tester.pump();
      expect(find.byType(AppDiffView), findsNothing);
      expect(store.changesShownFor(tab), isNull);
    });
  });

  group('RecordedChangesView', () {
    testWidgets('labels the recorded change and closes', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      int closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecordedChangesView(
              change: _record().changes!,
              title: 'notes.md',
              onClose: () => closed++,
            ),
          ),
        ),
      );
      expect(find.textContaining('recorded change'), findsOneWidget);
      expect(find.bySemanticsLabel('Added line 2: new'), findsOneWidget);
      expect(find.bySemanticsLabel('Removed line 2: old'), findsOneWidget);
      await tester.tap(find.byTooltip('Close changes and return to the file'));
      expect(closed, 1);
      handle.dispose();
    });
  });
}
