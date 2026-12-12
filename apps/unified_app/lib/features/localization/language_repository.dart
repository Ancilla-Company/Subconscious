import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// The `language` setting value that follows the engine host's language.
const String systemLanguage = 'system';

/// The language that is built in.
const String englishLanguage = 'en';

/// The engine-wide setting that holds the language every client follows.
const String languageSettingKey = 'language';

/// One language pack the engine lists.
@immutable
final class LanguageInfo {
  const LanguageInfo({
    required this.code,
    required this.name,
    required this.nativeName,
    required this.locale,
    this.version = 1,
    this.baseVersion,
    this.keyCount = 0,
  });

  factory LanguageInfo.fromJson(Map<String, dynamic> json) {
    String text(String key) => json[key] is String ? json[key] as String : '';
    int? number(String key) => json[key] is num ? (json[key] as num).toInt() : null;
    final String code = text('code');
    return LanguageInfo(
      code: code,
      name: text('name'),
      nativeName: text('nativeName'),
      locale: text('locale').isEmpty ? code : text('locale'),
      version: number('version') ?? 1,
      baseVersion: number('baseVersion'),
      keyCount: number('keyCount') ?? 0,
    );
  }

  final String code;
  final String name;
  final String nativeName;
  final String locale;
  final int version;
  final int? baseVersion;
  final int keyCount;

  /// What the picker shows: the language's own name.
  String get displayName => nativeName.isNotEmpty
      ? nativeName
      : name.isNotEmpty
      ? name
      : code;
}

/// The engine's language state: where the packs live, which one is in use and
/// what else is available.
@immutable
final class EngineLanguages {
  const EngineLanguages({
    required this.folder,
    required this.setting,
    required this.effective,
    required this.languages,
  });

  factory EngineLanguages.fromJson(Map<String, dynamic> json) {
    final Object? list = json['languages'];
    return EngineLanguages(
      folder: json['folder'] is String ? json['folder'] as String : '',
      setting: json['setting'] is String && (json['setting'] as String).isNotEmpty
          ? json['setting'] as String
          : systemLanguage,
      effective: json['effective'] is String && (json['effective'] as String).isNotEmpty
          ? json['effective'] as String
          : englishLanguage,
      languages: <LanguageInfo>[
        if (list is List)
          for (final Object? entry in list)
            if (entry is Map) LanguageInfo.fromJson(entry.cast<String, dynamic>()),
      ],
    );
  }

  /// The engine host's locales folder.
  final String folder;

  /// The engine-wide `language` setting (`system`, `en` or a pack code).
  final String setting;

  /// The code of the pack in use (`en` for English).
  final String effective;
  final List<LanguageInfo> languages;
}

/// How the app reaches the engine's language packs. The engine owns them; any
/// client (desktop, phone, browser, extension) uses this over REST.
abstract interface class LanguageRepository {
  /// The engine's language state.
  Future<EngineLanguages> list();

  /// One pack, or null when the engine has no usable pack with that code.
  Future<AppLanguagePack?> fetch(String code);

  /// Looks in the engine's locales folder again.
  Future<EngineLanguages> rescan();

  /// Adds or replaces a pack on the engine.
  Future<void> upload(String code, Map<String, dynamic> pack);

  /// Sets the engine-wide language for every client.
  Future<void> select(String setting);
}

/// [LanguageRepository] over the engine's REST API.
final class RestLanguageRepository implements LanguageRepository {
  const RestLanguageRepository(this._client);

  final RestEngineClient _client;

  @override
  Future<EngineLanguages> list() async =>
      EngineLanguages.fromJson(await _client.getLocales());

  @override
  Future<AppLanguagePack?> fetch(String code) async {
    try {
      return AppLanguagePack.tryParse(
        code,
        jsonEncode(await _client.getLocale(code)),
      );
    } on EngineApiException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<EngineLanguages> rescan() async =>
      EngineLanguages.fromJson(await _client.rescanLocales());

  @override
  Future<void> upload(String code, Map<String, dynamic> pack) async {
    await _client.putLocale(code, pack);
  }

  @override
  Future<void> select(String setting) async {
    await _client.putSettings(<EngineSetting>[
      EngineSetting(key: languageSettingKey, value: setting),
    ]);
  }
}

/// The last pack applied, kept on this device so the UI is translated before
/// the engine answers and while it is away.
@immutable
final class CachedLanguage {
  const CachedLanguage({
    required this.setting,
    required this.code,
    required this.source,
  });

  /// The engine-wide setting when it was saved.
  final String setting;

  /// The pack code (`en` means English, with no [source]).
  final String code;

  /// The pack's JSON text.
  final String source;
}

abstract interface class LanguageCache {
  Future<CachedLanguage?> load();
  Future<void> save(CachedLanguage value);
}

/// A cache that remembers nothing (first start, tests).
final class MemoryLanguageCache implements LanguageCache {
  MemoryLanguageCache([this.value]);

  CachedLanguage? value;

  @override
  Future<CachedLanguage?> load() async => value;

  @override
  Future<void> save(CachedLanguage next) async => value = next;
}

/// Keeps the cache in the platform's secure storage, which every platform
/// (including the browser and the extension) already uses for the app's other
/// per-device values. Failures are ignored: a cache that cannot be read is
/// just English until the engine answers.
final class SecureLanguageCache implements LanguageCache {
  SecureLanguageCache([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _key = 'subconscious.language.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<CachedLanguage?> load() async {
    try {
      final String? raw = await _storage.read(key: _key);
      if (raw == null) return null;
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final Object? setting = decoded['setting'];
      final Object? code = decoded['code'];
      final Object? source = decoded['source'];
      if (setting is! String || code is! String || source is! String) {
        return null;
      }
      return CachedLanguage(setting: setting, code: code, source: source);
    } on Object catch (error) {
      debugPrint('Could not read the cached language: $error');
      return null;
    }
  }

  @override
  Future<void> save(CachedLanguage value) async {
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode(<String, String>{
          'setting': value.setting,
          'code': value.code,
          'source': value.source,
        }),
      );
    } on Object catch (error) {
      debugPrint('Could not cache the language: $error');
    }
  }
}
