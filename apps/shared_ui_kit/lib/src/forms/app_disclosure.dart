import '../tokens/app_a11y.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

import '../tokens/app_radii.dart';
import '../tokens/app_spacing.dart';

/// A lightweight inline "show more" section for a form: a tappable [title] row
/// with a chevron that rotates, revealing [child] below it. Unlike
/// `AppExpansionCard` it draws no card chrome, so it sits inside an existing
/// form or card to tuck away fields most users do not need (an "Advanced"
/// group, say).
///
/// It keeps its own open/closed state. Pass [initiallyExpanded] to start open,
/// and [onExpansionChanged] to hear about toggles. The [child] is removed from
/// the layout while collapsed, so any controllers or state the fields rely on
/// should live above this widget (as they do in a form's State), not inside
/// the collapsed subtree.
final class AppDisclosure extends StatefulWidget {
  const AppDisclosure({
    required this.title,
    required this.child,
    this.subtitle,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
    this.enabled = true,
    super.key,
  });

  final String title;

  /// One line of muted guidance under the title.
  final String? subtitle;
  final Widget child;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// When false the header cannot be toggled; the section keeps its current
  /// open or closed state.
  final bool enabled;

  @override
  State<AppDisclosure> createState() => _AppDisclosureState();
}

class _AppDisclosureState extends State<AppDisclosure>
    with SingleTickerProviderStateMixin {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    if (!widget.enabled) return;
    setState(() => _expanded = !_expanded);
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color foreground = widget.enabled
        ? theme.colorScheme.onSurface
        : theme.disabledColor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // The same gap a field label leaves above itself (AppFieldLabel), so
        // the header does not sit against the field above.
        const SizedBox(height: 18),
        Semantics(
          button: true,
          expanded: _expanded,
          child: InkWell(
            onTap: widget.enabled ? _toggle : null,
            borderRadius: AppRadii.standard,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.row,
                horizontal: 8,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.title,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: foreground,
                          ),
                        ),
                        if (widget.subtitle case final String subtitle)
                          Text(
                            subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: AppA11y.motion(context, const Duration(milliseconds: 180)),
                    child: Icon(
                      FluentIcons.chevron_down_20_regular,
                      size: 16,
                      color: foreground,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          alignment: Alignment.topCenter,
          duration: AppA11y.motion(context, const Duration(milliseconds: 180)),
          curve: Curves.easeInOut,
          child: _expanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[widget.child],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
