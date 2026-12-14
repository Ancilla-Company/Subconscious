/// Builds the English template (`assets/locales/en.json`) from the
/// `tr('key', 'English')` calls in `lib/` and `../shared_ui_kit/lib/`.
///
/// Run from `apps/unified_app`:
///
///     dart run tool/extract_strings.dart          # rewrite the template
///     dart run tool/extract_strings.dart --check  # fail when it is stale
///
/// The test `test/localization_template_test.dart` runs the same check.
library;

import 'dart:convert';
import 'dart:io';

import 'string_extractor.dart';

const String templatePath = 'assets/locales/en.json';

/// The source folders that declare strings, relative to `apps/unified_app`.
const List<String> sourceDirectories = <String>[
  'lib',
  '../shared_ui_kit/lib',
];

ExtractionResult scanSources([String root = '.']) {
  final ExtractionResult result = ExtractionResult();
  for (final String dir in sourceDirectories) {
    final Directory directory = Directory('$root/$dir');
    if (!directory.existsSync()) continue;
    final List<File> files = directory
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .toList()
      ..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File file in files) {
      final String relative = file.path
          .replaceAll(r'\', '/')
          .replaceFirst('$root/', '');
      extractFrom(relative, file.readAsStringSync(), result);
    }
  }
  // One key, one English text.
  final Map<String, DeclaredString> seen = <String, DeclaredString>{};
  for (final DeclaredString s in result.strings) {
    final DeclaredString? first = seen[s.key];
    if (first == null) {
      seen[s.key] = s;
    } else if (first.english != s.english) {
      result.problems.add(
        BadDeclaration(
          s.file,
          s.line,
          '"${s.key}" has a different English text than at '
          '${first.file}:${first.line}',
        ),
      );
    }
  }
  return result;
}

/// The template as a map: `_meta` first, then every key sorted.
Map<String, Object?> buildTemplate(
  ExtractionResult result, {
  required int version,
}) {
  final Map<String, String> texts = <String, String>{
    for (final DeclaredString s in result.strings) s.key: s.english,
  };
  final List<String> keys = texts.keys.toList()..sort();
  return <String, Object?>{
    '_meta': <String, Object?>{
      'name': 'English',
      'nativeName': 'English',
      'locale': 'en',
      'version': version,
    },
    for (final String key in keys) key: texts[key],
  };
}

String encodeTemplate(Map<String, Object?> template) =>
    '${const JsonEncoder.withIndent('  ').convert(template)}\n';

/// The `en.json` on disk, or null.
Map<String, Object?>? readTemplate([String root = '.']) {
  final File file = File('$root/$templatePath');
  if (!file.existsSync()) return null;
  final Object? decoded = jsonDecode(file.readAsStringSync());
  return decoded is Map<String, Object?> ? decoded : null;
}

int templateVersion(Map<String, Object?>? template) {
  final Object? meta = template?['_meta'];
  if (meta is Map<String, Object?> && meta['version'] is int) {
    return meta['version']! as int;
  }
  return 1;
}

/// The engine's copy of the template, relative to `apps/unified_app`.
const String engineTemplatePath =
    '../../engine/src/subconscious_engine/locales/en.template.json';

/// Brings `assets/locales/en.json` up to date with the `tr()` calls (raising
/// its version when the texts changed) and copies it to the engine package.
/// The localisation test runs this first, so the files never need a manual
/// step. Returns what it changed, or an empty list. Declarations that cannot
/// be read are left to the caller (they are in [ExtractionResult.problems]).
List<String> syncTemplates([String root = '.']) {
  final ExtractionResult result = scanSources(root);
  final List<String> changed = <String>[];
  if (result.problems.isNotEmpty) return changed;
  final Map<String, Object?>? existing = readTemplate(root);
  final int version = templateVersion(existing);
  final Map<String, Object?> same = buildTemplate(result, version: version);
  final bool upToDate =
      existing != null && encodeTemplate(existing) == encodeTemplate(same);
  if (!upToDate) {
    final Map<String, Object?> next = buildTemplate(
      result,
      version: existing == null ? 1 : version + 1,
    );
    File('$root/$templatePath')
      ..createSync(recursive: true)
      ..writeAsStringSync(encodeTemplate(next));
    changed.add(templatePath);
  }
  final File source = File('$root/$templatePath');
  final File engine = File('$root/$engineTemplatePath');
  if (source.existsSync() && engine.parent.existsSync()) {
    final String text = source.readAsStringSync();
    if (!engine.existsSync() || engine.readAsStringSync() != text) {
      engine.writeAsStringSync(text);
      changed.add(engineTemplatePath);
    }
  }
  return changed;
}

void main(List<String> arguments) {
  final bool check = arguments.contains('--check');
  final ExtractionResult result = scanSources();
  if (result.problems.isNotEmpty) {
    stderr.writeln('Cannot read these declarations:');
    for (final BadDeclaration p in result.problems) {
      stderr.writeln('  $p');
    }
    exit(1);
  }
  final Map<String, Object?>? existing = readTemplate();
  final int version = templateVersion(existing);
  final Map<String, Object?> same = buildTemplate(result, version: version);
  final bool upToDate =
      existing != null && encodeTemplate(existing) == encodeTemplate(same);
  if (check) {
    if (!upToDate) {
      stderr.writeln('$templatePath is out of date: run '
          '`dart run tool/extract_strings.dart`.');
      exit(1);
    }
    stdout.writeln('$templatePath is up to date (${result.strings.length} uses).');
    return;
  }
  if (upToDate) {
    stdout.writeln('$templatePath is already up to date.');
    return;
  }
  // The texts changed: translators compare baseVersion with this number.
  final Map<String, Object?> next = buildTemplate(
    result,
    version: existing == null ? 1 : version + 1,
  );
  File(templatePath)
    ..createSync(recursive: true)
    ..writeAsStringSync(encodeTemplate(next));
  stdout.writeln('Wrote $templatePath (${next.length - 1} keys).');
}
