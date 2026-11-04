import 'package:flutter/material.dart';

import '../tokens/app_radii.dart';

/// One row of an [AppSuggestionList]: a leading [icon], a [title] and an
/// optional [subtitle] shown faint after the title (a file's folder, an
/// agent's description).
final class AppSuggestion {
  const AppSuggestion({
    required this.icon,
    required this.title,
    this.subtitle,
    this.subtitleRtl = false,
  });

  final IconData icon;
  final String title;

  /// Faint text after the title; null for none.
  final String? subtitle;

  /// Lays the [subtitle] out right-to-left, so a long file path ellipsises on
  /// the left and keeps its tail (the file's own folder) visible.
  final bool subtitleRtl;
}

/// The inline list of choices that drops over the chat composer while the user
/// is typing a `#file` tag or an `@agent` mention: a short, scrollable column
/// of [AppSuggestion] rows the user taps to pick one.
///
/// It paints its own filled, top-rounded surface so it sits flush on top of the
/// composer, and caps its height at [maxHeight] so a long list scrolls rather
/// than pushing the composer off screen. Feature code builds its rows from
/// [AppSuggestion] and handles the pick in [onSelected]; it never styles the
/// list itself, so the `#file` and `@agent` lists look identical.
final class AppSuggestionList extends StatelessWidget {
  const AppSuggestionList({
    required this.items,
    required this.onSelected,
    this.maxHeight = 168,
    super.key,
  });

  final List<AppSuggestion> items;

  /// Called with the index of the row the user tapped.
  final ValueChanged<int> onSelected;

  /// Height cap before the list scrolls.
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final TextStyle? base = theme.textTheme.bodyMedium;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadii.value),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: items.length,
          itemBuilder: (BuildContext context, int index) {
            final AppSuggestion item = items[index];
            return InkWell(
              onTap: () => onSelected(index),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Row(
                  children: <Widget>[
                    Icon(item.icon, size: 17, color: colors.onSurface),
                    const SizedBox(width: 10),
                    Text(item.title, style: base),
                    if (item.subtitle case final String subtitle)
                      if (subtitle.isNotEmpty) ...<Widget>[
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: item.subtitleRtl
                                ? TextDirection.rtl
                                : null,
                            style: base?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
