import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// One tab in the editor's tab bar.
///
/// A dot marks unsaved changes and a warning icon marks a file that no longer
/// matches the disk. A middle click closes the tab, as in most editors.
///
/// For a screen reader the tab is one button, named after the file and its
/// state ("main.dart, unsaved changes"), with the close button beside it.
final class FileTabButton extends StatelessWidget {
  const FileTabButton({
    required this.label,
    required this.selected,
    required this.dirty,
    required this.onTap,
    required this.onClose,
    this.warning = false,
    super.key,
  });

  final String label;
  final bool selected;
  final bool dirty;
  final bool warning;
  final VoidCallback onTap;
  final VoidCallback onClose;

  /// What a screen reader says for the tab: the name, then any state.
  String semanticLabelFor(BuildContext context) {
    final List<String> state = <String>[
      if (dirty) context.tr('editor.tab.unsaved', 'unsaved changes'),
      if (warning)
        context.tr(
          'editor.tab.mismatch',
          'file no longer matches the disk',
        ),
    ];
    return state.isEmpty ? label : '$label, ${state.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: label,
      child: Listener(
        onPointerDown: (PointerDownEvent event) {
          if (event.buttons == kMiddleMouseButton) onClose();
        },
        child: Material(
          color: selected
              ? colors.secondaryContainer
              : colors.surfaceContainerLow,
          borderRadius: AppRadii.standard,
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: 32,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // The tab itself. Its subtree is one semantics node, so the
                // text, icon and dot are not read separately.
                Semantics(
                  button: true,
                  selected: selected,
                  label: semanticLabelFor(context),
                  onTap: onTap,
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: onTap,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 10, right: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (warning) ...<Widget>[
                            Tooltip(
                              message: context.tr(
                                'editor.tab.mismatchTip',
                                'This file no longer matches the disk',
                              ),
                              child: Icon(
                                FluentIcons.warning_20_regular,
                                size: 14,
                                color: colors.error,
                              ),
                            ),
                            const SizedBox(width: 5),
                          ],
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: selected
                                        ? colors.onSecondaryContainer
                                        : null,
                                  ),
                            ),
                          ),
                          if (dirty) ...<Widget>[
                            const SizedBox(width: 7),
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: colors.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                          const SizedBox(width: 3),
                        ],
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 5),
                  child: AppIconButton(
                    tooltip: context.tr(
                      'editor.tab.close',
                      'Close {name}',
                      args: <String, Object?>{'name': label},
                    ),
                    onPressed: onClose,
                    icon: FluentIcons.dismiss_20_regular,
                    iconSize: 13,
                    size: AppIconButtonSize.tiny,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
