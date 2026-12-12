import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Tracks the translation work still to do. A user-visible English literal
/// written straight in a widget (`Text('..')`, `tooltip: '..'`, `hintText:
/// '..'`, `label: '..'`, `semanticLabel: '..'`, `title:`, `message:` ...) cannot
/// be translated; it must be `context.tr('key', 'English')`.
///
/// `hardcoded_strings_baseline.json` is the number of such literals per file
/// today. The count may only go down: a file that gains one fails, a new file
/// starts at zero. When you convert strings, lower the numbers with
///
///     $env:UPDATE_BASELINE='1'; flutter test test/localization_guard_test.dart
///
/// and the test prints what is left. It counts single-line literals (a lower
/// bound; texts built with `$interpolation` or split over lines also need
/// converting).
final RegExp _literal = RegExp(
  r"(\bText\(\s*|\btooltip:\s*|\bhintText:\s*|\bhint:\s*|\blabel:\s*|\blabelText:\s*|\bsemanticLabel:\s*|\bsemanticsLabel:\s*|\btitle:\s*(const Text\(\s*)?|\bhelperText:\s*|\bmessage:\s*|\bdescription:\s*|\bsubtitle:\s*|\bplaceholder:\s*|\berrorText:\s*)(?:const\s+)?'[^']*[A-Za-z][^']*'",
);

Map<String, int> _count() {
  final Map<String, int> counts = <String, int>{};
  for (final String root in <String>['lib', '../shared_ui_kit/lib']) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      int n = 0;
      for (final String line in entity.readAsLinesSync()) {
        final String t = line.trimLeft();
        if (t.startsWith('//')) continue;
        n += _literal.allMatches(line).length;
      }
      if (n > 0) {
        final String name = entity.path.replaceAll(r'\', '/');
        counts[name.replaceFirst('../shared_ui_kit/lib/', 'kit/')] = n;
      }
    }
  }
  return counts;
}

void main() {
  const String baselinePath = 'test/hardcoded_strings_baseline.json';

  test('hard-coded English literals do not grow, and the rest is reported', () {
    final Map<String, int> now = _count();
    final int total = now.values.fold(0, (int a, int b) => a + b);
    if (Platform.environment['UPDATE_BASELINE'] == '1') {
      final List<String> keys = now.keys.toList()..sort();
      File(baselinePath).writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(<String, Object>{
          '_total': total,
          for (final String k in keys) k: now[k]!,
        })}\n',
      );
    }
    final Object? decoded = jsonDecode(File(baselinePath).readAsStringSync());
    final Map<String, Object?> baseline = decoded! as Map<String, Object?>;
    final List<String> grew = <String>[];
    for (final MapEntry<String, int> entry in now.entries) {
      final int allowed = (baseline[entry.key] as int?) ?? 0;
      if (entry.value > allowed) {
        grew.add('${entry.key}: ${entry.value} (allowed $allowed)');
      }
    }
    // ignore: avoid_print
    print(
      'Untranslated literals left: $total in ${now.length} files '
      '(baseline ${baseline['_total']}).',
    );
    expect(
      grew,
      isEmpty,
      reason: 'New user-visible English literal. Use context.tr(key, English) '
          'instead, then run `dart run tool/extract_strings.dart`.\n'
          '${grew.join('\n')}',
    );
  });
}
