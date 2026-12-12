import '../settings/controller/settings_controller.dart';

/// Where the island sits (in physical screen pixels, as the operating system
/// reports them).
///
/// [x] and [y] are null until the user has moved it; the platform then puts
/// it at its default spot (top centre of the main screen).
final class IslandPlacement {
  const IslandPlacement({this.x, this.y});

  /// The settings value for [IslandPlacementStore]: `x,y,0`, with empty
  /// coordinates when the island was never moved. The last field is the
  /// island's old "collapsed" flag: the island has no collapsed state any
  /// more, so it is read and ignored, and written as `0` so the value keeps
  /// its three-part shape.
  static IslandPlacement parse(String? value) {
    if (value == null || value.trim().isEmpty) return const IslandPlacement();
    final List<String> parts = value.split(',');
    if (parts.length != 3) return const IslandPlacement();
    final double? x = double.tryParse(parts[0]);
    final double? y = double.tryParse(parts[1]);
    if (x == null || y == null || !x.isFinite || !y.isFinite) {
      return const IslandPlacement();
    }
    return IslandPlacement(x: x, y: y);
  }

  final double? x;
  final double? y;

  bool get hasPosition => x != null && y != null;

  String encode() => '${x?.round() ?? ''},${y?.round() ?? ''},0';

  IslandPlacement copyWith({double? x, double? y}) =>
      IslandPlacement(x: x ?? this.x, y: y ?? this.y);

  Map<String, Object?> toMap() => <String, Object?>{
    if (hasPosition) 'x': x,
    if (hasPosition) 'y': y,
  };

  @override
  bool operator ==(Object other) =>
      other is IslandPlacement &&
      other.x?.round() == x?.round() &&
      other.y?.round() == y?.round();

  @override
  int get hashCode => Object.hash(x?.round(), y?.round());
}
/// Keeps the island's [IslandPlacement] between runs.
abstract interface class IslandPlacementStore {
  IslandPlacement load();
  Future<void> save(IslandPlacement placement);
}

/// [IslandPlacementStore] in the app's per-client settings (the same store as
/// the theme and the panel layout), under [key].
final class SettingsIslandPlacementStore implements IslandPlacementStore {
  SettingsIslandPlacementStore(this.settings);

  /// The settings key is unchanged from the island's first version, so a
  /// position the user already chose is kept.
  static const String key = 'desktop_island';

  final DashboardSettingsController settings;

  @override
  IslandPlacement load() => IslandPlacement.parse(settings.generalSettings[key]);

  @override
  Future<void> save(IslandPlacement placement) =>
      settings.updateGeneralSetting(key, placement.encode());
}
