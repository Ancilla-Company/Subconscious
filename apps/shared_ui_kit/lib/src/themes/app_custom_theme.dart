import 'dart:convert';

import 'package:flutter/material.dart';

import '../tokens/app_colors.dart';

/// Parses `#RRGGBB` or `#AARRGGBB` (case-insensitive, surrounding spaces
/// ignored). Null for anything else.
Color? parseAppHexColor(Object? value) {
  if (value is! String) return null;
  final String text = value.trim();
  if (!RegExp(r'^#(?:[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$').hasMatch(text)) {
    return null;
  }
  final int raw = int.parse(text.substring(1), radix: 16);
  return Color(text.length == 7 ? 0xFF000000 | raw : raw);
}

/// `#RRGGBB` for an opaque colour, `#AARRGGBB` otherwise.
String appHexColor(Color color) {
  final int argb = color.toARGB32();
  final String hex = argb.toRadixString(16).padLeft(8, '0').toUpperCase();
  return (argb >>> 24) == 0xFF ? '#${hex.substring(2)}' : '#$hex';
}

/// WCAG contrast ratio between two opaque colours (1 to 21).
double appContrastRatio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double lighter = la > lb ? la : lb;
  final double darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// Black or white, whichever reads better on [background].
Color appReadableOn(Color background) =>
    appContrastRatio(Colors.black, background) >=
        appContrastRatio(Colors.white, background)
    ? Colors.black
    : Colors.white;

/// A user's custom colour theme. Created only by the assistant's `theme_*`
/// engine tools (there is no screen to build one) and stored engine-wide in
/// the `custom_themes` setting; the General settings theme picker lists it
/// next to the built-in themes.
///
/// A theme names only the roles it wants; [colorScheme] derives the rest from
/// [brightness] and the `primary` colour.
@immutable
final class AppCustomTheme {
  const AppCustomTheme({
    required this.id,
    required this.name,
    this.brightness = Brightness.light,
    this.showBorders = true,
    this.colors = const <String, Color>{},
  });

  /// Roles that map onto [ColorScheme].
  static const List<String> schemeRoles = <String>[
    'primary',
    'onPrimary',
    'primaryContainer',
    'onPrimaryContainer',
    'secondary',
    'onSecondary',
    'secondaryContainer',
    'onSecondaryContainer',
    'tertiary',
    'onTertiary',
    'surface',
    'onSurface',
    'onSurfaceVariant',
    'surfaceContainerLowest',
    'surfaceContainerLow',
    'surfaceContainer',
    'surfaceContainerHigh',
    'surfaceContainerHighest',
    'inverseSurface',
    'onInverseSurface',
    'outline',
    'outlineVariant',
    'error',
    'onError',
    'errorContainer',
    'onErrorContainer',
  ];

  /// Roles that live in [AppThemeColors].
  static const List<String> extraRoles = <String>[
    'statusConnected',
    'statusConnecting',
    'statusDisconnected',
    'highlightFind',
    'highlightFindCurrent',
  ];

  /// The `colour_theme` setting value that selects this theme.
  static const String settingPrefix = 'custom:';

  final String id;
  final String name;
  final Brightness brightness;
  final bool showBorders;

  /// Role name (see [schemeRoles] and [extraRoles]) to colour.
  final Map<String, Color> colors;

  String get settingValue => '$settingPrefix$id';

  /// Reads one stored theme; null when it has no id. Unknown roles and bad
  /// colour codes are skipped.
  static AppCustomTheme? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? id = json['id'];
    if (id is! String || id.trim().isEmpty) return null;
    final Object? name = json['name'];
    final Map<String, Color> colors = <String, Color>{};
    final Object? rawColors = json['colors'];
    if (rawColors is Map) {
      for (final MapEntry<Object?, Object?> entry in rawColors.entries) {
        final String role = '${entry.key}';
        final Color? color = parseAppHexColor(entry.value);
        if (color != null &&
            (schemeRoles.contains(role) || extraRoles.contains(role))) {
          colors[role] = color;
        }
      }
    }
    return AppCustomTheme(
      id: id.trim(),
      name: name is String && name.trim().isNotEmpty ? name.trim() : id.trim(),
      brightness: '${json['brightness']}'.toLowerCase() == 'dark'
          ? Brightness.dark
          : Brightness.light,
      showBorders: json['showBorders'] != false,
      colors: Map<String, Color>.unmodifiable(colors),
    );
  }

  /// The themes in the stored `custom_themes` value
  /// (`{"themes": [...]}`). Empty when missing or malformed.
  static List<AppCustomTheme> listFromSetting(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <AppCustomTheme>[];
    try {
      final Object? decoded = jsonDecode(raw);
      final Object? listed = decoded is Map ? decoded['themes'] : null;
      if (listed is! List) return const <AppCustomTheme>[];
      return List<AppCustomTheme>.unmodifiable(<AppCustomTheme>[
        for (final Object? item in listed)
          if (fromJson(item) case final AppCustomTheme theme) theme,
      ]);
    } on FormatException {
      return const <AppCustomTheme>[];
    }
  }

  Map<String, Object> toJson() => <String, Object>{
    'id': id,
    'name': name,
    'brightness': brightness == Brightness.dark ? 'dark' : 'light',
    'showBorders': showBorders,
    'colors': <String, String>{
      for (final MapEntry<String, Color> entry in colors.entries)
        entry.key: appHexColor(entry.value),
    },
  };

  /// The full colour scheme: the named roles exactly as given, every other
  /// role derived. Surfaces follow a given `surface`; a text colour that is
  /// not given is the derived one when it reads at 4.5:1 on its background,
  /// else black or white.
  ColorScheme colorScheme() {
    final Color seed =
        colors['primary'] ?? colors['secondary'] ?? AppColors.seed;
    final ColorScheme base = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    final Map<String, Color> roles = <String, Color>{
      'primary': base.primary,
      'onPrimary': base.onPrimary,
      'primaryContainer': base.primaryContainer,
      'onPrimaryContainer': base.onPrimaryContainer,
      'secondary': base.secondary,
      'onSecondary': base.onSecondary,
      'secondaryContainer': base.secondaryContainer,
      'onSecondaryContainer': base.onSecondaryContainer,
      'tertiary': base.tertiary,
      'onTertiary': base.onTertiary,
      'surface': base.surface,
      'onSurface': base.onSurface,
      'onSurfaceVariant': base.onSurfaceVariant,
      'surfaceContainerLowest': base.surfaceContainerLowest,
      'surfaceContainerLow': base.surfaceContainerLow,
      'surfaceContainer': base.surfaceContainer,
      'surfaceContainerHigh': base.surfaceContainerHigh,
      'surfaceContainerHighest': base.surfaceContainerHighest,
      'inverseSurface': base.inverseSurface,
      'onInverseSurface': base.onInverseSurface,
      'outline': base.outline,
      'outlineVariant': base.outlineVariant,
      'error': base.error,
      'onError': base.onError,
      'errorContainer': base.errorContainer,
      'onErrorContainer': base.onErrorContainer,
    };
    final Color? surface = colors['surface'];
    if (surface != null) {
      // Containers step from the given surface towards its text colour, so a
      // theme with only `surface` keeps its own hue on cards and fields.
      final Color text = colors['onSurface'] ?? appReadableOn(surface);
      final Color outer = brightness == Brightness.dark
          ? Colors.black
          : Colors.white;
      roles['onSurface'] = text;
      roles['onSurfaceVariant'] = Color.lerp(text, surface, 0.25)!;
      roles['surfaceContainerLowest'] = Color.lerp(surface, outer, 0.5)!;
      roles['surfaceContainerLow'] = Color.lerp(surface, text, 0.03)!;
      roles['surfaceContainer'] = Color.lerp(surface, text, 0.06)!;
      roles['surfaceContainerHigh'] = Color.lerp(surface, text, 0.09)!;
      roles['surfaceContainerHighest'] = Color.lerp(surface, text, 0.12)!;
      roles['outline'] = Color.lerp(text, surface, 0.45)!;
      roles['outlineVariant'] = Color.lerp(text, surface, 0.8)!;
      roles['inverseSurface'] = text;
      roles['onInverseSurface'] = surface;
    }
    for (final String role in schemeRoles) {
      if (colors[role] case final Color given) roles[role] = given;
    }
    for (final (String text, String background) in _textPairs) {
      if (colors.containsKey(text)) continue;
      final Color onColor = roles[text]!;
      final Color under = roles[background]!;
      if (appContrastRatio(onColor, under) < 4.5) {
        roles[text] = appReadableOn(under);
      }
    }
    return base.copyWith(
      primary: roles['primary'],
      onPrimary: roles['onPrimary'],
      primaryContainer: roles['primaryContainer'],
      onPrimaryContainer: roles['onPrimaryContainer'],
      secondary: roles['secondary'],
      onSecondary: roles['onSecondary'],
      secondaryContainer: roles['secondaryContainer'],
      onSecondaryContainer: roles['onSecondaryContainer'],
      tertiary: roles['tertiary'],
      onTertiary: roles['onTertiary'],
      surface: roles['surface'],
      onSurface: roles['onSurface'],
      onSurfaceVariant: roles['onSurfaceVariant'],
      surfaceContainerLowest: roles['surfaceContainerLowest'],
      surfaceContainerLow: roles['surfaceContainerLow'],
      surfaceContainer: roles['surfaceContainer'],
      surfaceContainerHigh: roles['surfaceContainerHigh'],
      surfaceContainerHighest: roles['surfaceContainerHighest'],
      inverseSurface: roles['inverseSurface'],
      onInverseSurface: roles['onInverseSurface'],
      outline: roles['outline'],
      outlineVariant: roles['outlineVariant'],
      error: roles['error'],
      onError: roles['onError'],
      errorContainer: roles['errorContainer'],
      onErrorContainer: roles['onErrorContainer'],
    );
  }

  /// The non-scheme colours, with the defaults for any not given.
  AppThemeColors themeColors() => AppThemeColors(
    statusConnected: colors['statusConnected'] ?? AppColors.statusConnected,
    statusConnecting: colors['statusConnecting'] ?? AppColors.statusConnecting,
    statusDisconnected:
        colors['statusDisconnected'] ?? AppColors.statusDisconnected,
    highlightFind: colors['highlightFind'] ?? AppColors.highlightFind,
    highlightFindCurrent:
        colors['highlightFindCurrent'] ?? AppColors.highlightFindCurrent,
    showBorders: showBorders,
  );

  static const List<(String, String)> _textPairs = <(String, String)>[
    ('onPrimary', 'primary'),
    ('onPrimaryContainer', 'primaryContainer'),
    ('onSecondary', 'secondary'),
    ('onSecondaryContainer', 'secondaryContainer'),
    ('onTertiary', 'tertiary'),
    ('onSurface', 'surface'),
    ('onInverseSurface', 'inverseSurface'),
    ('onError', 'error'),
    ('onErrorContainer', 'errorContainer'),
  ];

  @override
  bool operator ==(Object other) =>
      other is AppCustomTheme &&
      other.id == id &&
      other.name == name &&
      other.brightness == brightness &&
      other.showBorders == showBorders &&
      _sameColors(other.colors);

  bool _sameColors(Map<String, Color> other) =>
      other.length == colors.length &&
      colors.entries.every(
        (MapEntry<String, Color> entry) => other[entry.key] == entry.value,
      );

  @override
  int get hashCode => Object.hash(
    id,
    name,
    brightness,
    showBorders,
    Object.hashAllUnordered(
      colors.entries.map(
        (MapEntry<String, Color> e) => Object.hash(e.key, e.value),
      ),
    ),
  );
}
