import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../tokens/app_radii.dart';

/// The logo of a linked service (Jira, GitHub, a mailbox...), or a placeholder.
///
/// [image] is whatever the app can load for the service, typically its website's icon from the
/// engine. While it loads, when it is null, or when it fails to load, a tile with the first letter
/// of [name] is shown instead, so a row never jumps or shows a broken-image icon. A service that
/// has no website (so no logo) simply passes no [image].
final class AppServiceLogo extends StatelessWidget {
  const AppServiceLogo({
    required this.name,
    this.image,
    this.size = 36,
    super.key,
  });

  /// The service's name; used for the placeholder letter and as the accessible label.
  final String name;

  /// The logo, or null for the placeholder.
  final ImageProvider? image;

  /// Width and height in logical pixels.
  final double size;

  /// The first letter or digit of [name] in upper case, or null when it has none.
  @visibleForTesting
  static String? initialOf(String name) {
    for (final int rune in name.runes) {
      final String char = String.fromCharCode(rune);
      if (RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(char)) {
        return char.toUpperCase();
      }
    }
    return null;
  }

  Widget _placeholder(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String? initial = initialOf(name);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: AppRadii.standard,
      ),
      child: Center(
        child: initial == null
            ? Icon(
                FluentIcons.plug_connected_20_regular,
                size: size * 0.5,
                color: colors.onSurfaceVariant,
              )
            : Text(
                initial,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontSize: size * 0.45,
                  fontWeight: FontWeight.w600,
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ImageProvider? source = image;
    return Semantics(
      label: name.isEmpty
          ? context.tr('kit.serviceLogo', 'Service logo')
          : context.tr('kit.namedLogo', '{name} logo', args: {'name': name}),
      image: true,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: size,
        child: source == null
            ? _placeholder(context)
            : ClipRRect(
                borderRadius: AppRadii.standard,
                child: Image(
                  image: source,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.medium,
                  // Show the placeholder until the first frame, and if loading fails.
                  frameBuilder:
                      (
                        BuildContext context,
                        Widget child,
                        int? frame,
                        bool wasSynchronouslyLoaded,
                      ) => frame == null && !wasSynchronouslyLoaded
                      ? _placeholder(context)
                      : child,
                  errorBuilder:
                      (BuildContext context, Object error, StackTrace? stack) =>
                          _placeholder(context),
                ),
              ),
      ),
    );
  }
}
