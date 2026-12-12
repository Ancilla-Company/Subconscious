import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import 'language_repository.dart';

export 'language_repository.dart'
    show englishLanguage, systemLanguage, EngineLanguages, LanguageInfo;

/// One entry of the Language picker.
@immutable
final class LanguageChoice {
  const LanguageChoice(this.code, this.label);

  /// The value stored in the engine-wide `language` setting.
  final String code;

  /// What the picker shows: the language's own name.
  final String label;
}

/// Gives the Language picker its [LanguageController]; rebuilds it when the
/// list of languages changes.
class LanguageControllerScope extends InheritedNotifier<LanguageController> {
  const LanguageControllerScope({
    required LanguageController controller,
    required super.child,
    super.key,
  }) : super(notifier: controller);

  static LanguageController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<LanguageControllerScope>()
      ?.notifier;
}

/// The language every client follows: the engine's.
///
/// The engine owns the language packs and the engine-wide `language` setting
/// (`system` follows the engine host, `en`, or a pack code). This controller
/// fetches the pack in use from the engine over REST, applies it to
/// [strings], and keeps the last one in a [LanguageCache] so the UI is
/// translated before the engine answers and while it is away. With no cache
/// and no engine the app is English.
class LanguageController extends ChangeNotifier {
  LanguageController({
    AppStrings? strings,
    LanguageRepository? Function()? repository,
    LanguageCache? cache,
  }) : strings = strings ?? AppStrings(),
       _repository = repository ?? (() => null),
       _cache = cache ?? MemoryLanguageCache() {
    AppStrings.current = this.strings;
  }

  final AppStrings strings;
  final LanguageRepository? Function() _repository;
  final LanguageCache _cache;

  /// What the engine last said (null until it has answered once).
  EngineLanguages? engine;

  /// The engine-wide `language` setting as last known.
  String _setting = systemLanguage;

  /// The code of the pack in use (`en` for English).
  String _effective = englishLanguage;

  /// The last failed request, shown next to the picker.
  Object? error;

  int _refreshVersion = 0;

  String get setting => _setting;

  /// The code of the pack applied now (`en` for English).
  String get effective => _effective;

  /// The packs the engine lists (empty until it has answered).
  List<LanguageInfo> get languages =>
      engine?.languages ?? const <LanguageInfo>[];

  /// The engine host's locales folder, or null until the engine has answered.
  String? get folder {
    final String? value = engine?.folder;
    return value == null || value.isEmpty ? null : value;
  }

  /// Whether the engine has answered (the picker can be used).
  bool get isOnline => engine != null;

  /// Applies the cached pack so the UI is translated before the engine
  /// answers, then asks the engine. Call once at startup.
  Future<void> start() async {
    final CachedLanguage? cached = await _cache.load();
    if (cached != null && engine == null && _effective == englishLanguage) {
      _setting = cached.setting;
      if (cached.code != englishLanguage) {
        final AppLanguagePack? pack = AppLanguagePack.tryParse(
          cached.code,
          cached.source,
        );
        if (pack != null) {
          strings.apply(pack);
          _effective = pack.code;
        }
      }
      notifyListeners();
    }
    await refresh();
  }

  /// Asks the engine which language is in use and applies it. Without a
  /// connection, or when the engine cannot be read, whatever is applied now
  /// (the cache, else English) stays. Never throws.
  Future<void> refresh({bool rescan = false}) async {
    final LanguageRepository? repository = _repository();
    if (repository == null) return;
    final int version = ++_refreshVersion;
    try {
      final EngineLanguages state = rescan
          ? await repository.rescan()
          : await repository.list();
      AppLanguagePack? pack;
      if (state.effective.toLowerCase() != englishLanguage) {
        pack = await repository.fetch(state.effective);
      }
      if (version != _refreshVersion) return;
      engine = state;
      _setting = state.setting;
      error = null;
      _effective = pack?.code ?? englishLanguage;
      strings.apply(pack);
      notifyListeners();
      await _cache.save(
        CachedLanguage(
          setting: state.setting,
          code: _effective,
          source: pack?.toSource() ?? '',
        ),
      );
    } on Object catch (caught) {
      debugPrint('Could not load the language from the engine: $caught');
      if (version != _refreshVersion) return;
      error = caught;
      notifyListeners();
    }
  }

  /// Looks in the engine's locales folder again.
  Future<void> rescan() => refresh(rescan: true);

  /// Sets the engine-wide language. Every client (this one too, through the
  /// engine's `ui.language.changed` event or the refresh here) follows.
  Future<void> select(String? choice) async {
    final String next = (choice == null || choice.trim().isEmpty)
        ? systemLanguage
        : choice.trim();
    final LanguageRepository? repository = _repository();
    if (repository == null) return;
    final String previous = _setting;
    _setting = next;
    error = null;
    notifyListeners();
    try {
      await repository.select(next);
    } on Object catch (caught) {
      _setting = previous;
      error = caught;
      notifyListeners();
      return;
    }
    await refresh();
  }

  /// Adds or replaces the pack [code] on the engine from [pack]'s JSON.
  /// Returns an error text, or null when the engine took it.
  Future<String?> upload(String code, Map<String, dynamic> pack) async {
    final LanguageRepository? repository = _repository();
    if (repository == null) return null;
    try {
      await repository.upload(code, pack);
    } on Object catch (caught) {
      error = caught;
      notifyListeners();
      return '$caught';
    }
    await refresh();
    return null;
  }

  /// The picker's entries: the engine host's default, English, then each pack
  /// the engine lists. [systemLabel] and [englishLabel] are passed in so they
  /// can be translated.
  List<LanguageChoice> choices({
    required String systemLabel,
    String englishLabel = 'English',
  }) {
    final List<LanguageChoice> choices = <LanguageChoice>[
      LanguageChoice(systemLanguage, systemLabel),
      LanguageChoice(englishLanguage, englishLabel),
    ];
    final Set<String> labels = <String>{systemLabel, englishLabel};
    for (final LanguageInfo info in languages) {
      if (info.code.toLowerCase() == englishLanguage) continue;
      // Two packs with the same name (fr and fr-CA both "Français") are told
      // apart by their code.
      final String label = labels.contains(info.displayName)
          ? '${info.displayName} (${info.code})'
          : info.displayName;
      labels.add(label);
      choices.add(LanguageChoice(info.code, label));
    }
    return choices;
  }
}
