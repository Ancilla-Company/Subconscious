import 'dart:convert';

import 'package:flutter/widgets.dart';

/// One language file: a `_meta` block and a flat key -> text map.
///
/// ```json
/// {
///   "_meta": {"name": "French", "nativeName": "Français", "locale": "fr",
///             "version": 1, "baseVersion": 1},
///   "chat.search.hint": "Rechercher dans ce fil"
/// }
/// ```
///
/// Texts may contain `{placeholders}`; they are filled in by name.
@immutable
final class AppLanguagePack {
  const AppLanguagePack({
    required this.code,
    required this.name,
    required this.nativeName,
    required this.locale,
    required this.version,
    required this.baseVersion,
    required this.strings,
  });

  /// The file name without `.json`; the value stored in the language setting.
  final String code;

  /// The language's name in English (`French`).
  final String name;

  /// The language's own name (`Français`); what the picker lists.
  final String nativeName;

  /// The BCP 47 tag the pack is for (`fr`, `pt-BR`); used to follow the device.
  final String locale;
  final int version;

  /// The version of the English template this pack was translated from.
  final int? baseVersion;
  final Map<String, String> strings;

  /// The pack as JSON text (what [tryParse] reads); used to cache a pack.
  String toSource() => jsonEncode(<String, Object?>{
    '_meta': <String, Object?>{
      'name': name,
      'nativeName': nativeName,
      'locale': locale,
      'version': version,
      'baseVersion': ?baseVersion,
    },
    ...strings,
  });

  /// The text the picker shows for this language.
  String get displayName => nativeName.isNotEmpty
      ? nativeName
      : name.isNotEmpty
      ? name
      : code;

  /// Reads a language file. Returns null (never throws) for anything that is
  /// not a JSON object, so one bad file cannot break the app. Non-string
  /// values are skipped.
  static AppLanguagePack? tryParse(String code, String source) {
    try {
      final Object? decoded = jsonDecode(source);
      if (decoded is! Map<String, Object?>) return null;
      final Object? meta = decoded['_meta'];
      final Map<String, Object?> info = meta is Map<String, Object?>
          ? meta
          : const <String, Object?>{};
      String text(String key) {
        final Object? value = info[key];
        return value is String ? value.trim() : '';
      }

      int? number(String key) {
        final Object? value = info[key];
        return value is int ? value : int.tryParse('${value ?? ''}');
      }

      final Map<String, String> strings = <String, String>{
        for (final MapEntry<String, Object?> entry in decoded.entries)
          if (!entry.key.startsWith('_') && entry.value is String)
            entry.key: entry.value! as String,
      };
      final String locale = text('locale');
      return AppLanguagePack(
        code: code,
        name: text('name'),
        nativeName: text('nativeName'),
        locale: locale.isEmpty ? code : locale,
        version: number('version') ?? 1,
        baseVersion: number('baseVersion'),
        strings: strings,
      );
    } on FormatException {
      return null;
    }
  }
}

/// Fills `{name}` placeholders in [template] from [args]. Unknown
/// placeholders are left as written.
String fillPlaceholders(String template, Map<String, Object?>? args) {
  if (args == null || args.isEmpty || !template.contains('{')) return template;
  return template.replaceAllMapped(RegExp(r'\{([A-Za-z0-9_]+)\}'), (Match m) {
    final String name = m.group(1)!;
    return args.containsKey(name) ? '${args[name]}' : m.group(0)!;
  });
}

/// The app's UI texts. English is the default written next to each use, so the
/// app reads correctly with no language file at all; the selected pack only
/// overrides keys, and a key it lacks stays English.
class AppStrings extends ChangeNotifier {
  AppStrings();

  /// The texts of the language in use, by key (empty means English).
  Map<String, String> _table = const <String, String>{};
  String _code = 'en';

  /// The strings the widgets without a context read (see [trs]). Set by the
  /// app at startup; defaults to an English-only instance.
  static AppStrings current = AppStrings();

  /// The language code in use (`en` when no pack is applied).
  String get languageCode => _code;

  /// Applies [pack] (null: English).
  void apply(AppLanguagePack? pack) {
    _table = pack?.strings ?? const <String, String>{};
    _code = pack?.code ?? 'en';
    notifyListeners();
  }

  /// The text for [key]: the pack's, else [fallback] (the English default).
  String t(String key, String fallback, {Map<String, Object?>? args}) {
    final String? translated = _table[key];
    return fillPlaceholders(
      translated == null || translated.isEmpty ? fallback : translated,
      args,
    );
  }
}

/// Provides [AppStrings] to the tree; widgets that call [AppTr.tr] rebuild
/// when the language changes.
class AppStringsScope extends InheritedNotifier<AppStrings> {
  const AppStringsScope({
    required AppStrings strings,
    required super.child,
    super.key,
  }) : super(notifier: strings);

  static AppStrings? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppStringsScope>()
      ?.notifier;
}

extension AppTr on BuildContext {
  /// The text for [key] in the language in use. [fallback] is the English
  /// text and must be a plain string literal so `tool/extract_strings.dart`
  /// can build the English template from it. Without a scope it is returned.
  String tr(String key, String fallback, {Map<String, Object?>? args}) =>
      (AppStringsScope.maybeOf(this) ?? AppStrings.current).t(
        key,
        fallback,
        args: args,
      );
}

/// Like [AppTr.tr] for code with no [BuildContext] (controllers, getters read
/// during a rebuild). It does not subscribe: call it from something that
/// rebuilds on a language change.
String trs(String key, String fallback, {Map<String, Object?>? args}) =>
    AppStrings.current.t(key, fallback, args: args);
