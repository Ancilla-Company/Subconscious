import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../forms/app_form_theme.dart';
import '../forms/app_form_widgets.dart';
import '../l10n/app_strings.dart';
import '../tokens/app_radii.dart';
import 'app_icon_button.dart';

/// The one find / search bar that floats over a surface: a text editor, a
/// chat. A raised `surfaceContainerHigh` card with 4 px of padding on every
/// side and no border, holding (left to right) an optional [leading] control,
/// the search field, optional [toggles], a result [status], previous and next
/// buttons and a close button. [below] adds a second row under the field (the
/// editor's replace row).
///
/// Keys: Enter is next, Shift+Enter is previous, Esc closes. The status is a
/// live region, so a screen reader hears "3 of 14" or "No results" as it
/// changes. The bar builds its own [appFormTheme], so it looks the same
/// wherever it is placed.
final class AppFloatingSearchBar extends StatelessWidget {
  const AppFloatingSearchBar({
    required this.controller,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
    this.focusNode,
    this.hintText,
    this.fieldLabel,
    this.onChanged,
    this.leading,
    this.toggles = const <Widget>[],
    this.status = '',
    this.statusSemanticLabel,
    this.statusIsError = false,
    this.below,
    this.canStep = true,
    this.autofocus = false,
    this.previousTooltip,
    this.nextTooltip,
    this.closeTooltip,
    this.maxWidth = 460,
    this.minTouchTarget,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;

  /// Placeholder text; defaults to the translated "Find".
  final String? hintText;

  /// What a screen reader calls the field; defaults to [hintText].
  final String? fieldLabel;
  final ValueChanged<String>? onChanged;

  /// Steps to the next / previous match. Also bound to Enter / Shift+Enter.
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  /// A control before the field (the editor's show-replace chevron).
  final Widget? leading;

  /// Option toggles after the field (match case, whole word, regex).
  final List<Widget> toggles;

  /// The result text ("3 of 14", "No results"); empty hides it.
  final String status;

  /// What a screen reader says for [status]; defaults to the text itself.
  final String? statusSemanticLabel;
  final bool statusIsError;

  /// A row under the field, aligned with it.
  final Widget? below;

  /// False disables previous / next (no matches).
  final bool canStep;
  final bool autofocus;
  final String? previousTooltip;
  final String? nextTooltip;
  final String? closeTooltip;
  final double maxWidth;
  final double? minTouchTarget;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final String hint = hintText ?? context.tr('kit.search.find', 'Find');
    return Theme(
      data: appFormTheme(context),
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.enter): onNext,
          const SingleActivator(LogicalKeyboardKey.enter, shift: true):
              onPrevious,
          const SingleActivator(LogicalKeyboardKey.escape): onClose,
        },
        child: Material(
          elevation: 4,
          color: colors.surfaceContainerHigh,
          borderRadius: AppRadii.standard,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Padding(
              // 4 px on every side, the same as the toolbar it floats over.
              padding: const EdgeInsets.all(4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      if (leading != null) ...<Widget>[
                        leading!,
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Semantics(
                          label: fieldLabel ?? hint,
                          child: AppTextField(
                            controller: controller,
                            focusNode: focusNode,
                            hintText: hint,
                            autofocus: autofocus,
                            height: 32,
                            onChanged: onChanged,
                            // Enter steps to the next match; focus stays here.
                            onEditingComplete: () {},
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      ...toggles,
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 56),
                        child: Semantics(
                          container: true,
                          liveRegion: true,
                          label: status.isEmpty
                              ? null
                              : (statusSemanticLabel ?? status),
                          excludeSemantics: true,
                          child: Text(
                            status,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: statusIsError
                                      ? colors.error
                                      : colors.onSurfaceVariant,
                                ),
                          ),
                        ),
                      ),
                      AppIconButton(
                        icon: FluentIcons.arrow_up_20_regular,
                        tooltip:
                            previousTooltip ??
                            context.tr(
                              'kit.search.previous',
                              'Previous match (Shift+Enter)',
                            ),
                        minTouchTarget: minTouchTarget,
                        onPressed: canStep ? onPrevious : null,
                      ),
                      AppIconButton(
                        icon: FluentIcons.arrow_down_20_regular,
                        tooltip:
                            nextTooltip ??
                            context.tr('kit.search.next', 'Next match (Enter)'),
                        minTouchTarget: minTouchTarget,
                        onPressed: canStep ? onNext : null,
                      ),
                      AppIconButton(
                        icon: FluentIcons.dismiss_20_regular,
                        tooltip:
                            closeTooltip ??
                            context.tr('kit.search.close', 'Close (Esc)'),
                        minTouchTarget: minTouchTarget,
                        onPressed: onClose,
                      ),
                    ],
                  ),
                  if (below != null) below!,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
