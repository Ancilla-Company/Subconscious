import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../forms/app_form_widgets.dart';
import '../l10n/app_strings.dart';
import '../tokens/app_spacing.dart';
import 'app_dialog.dart';
import 'app_list_row.dart';
import 'app_search_field.dart';

/// A small icon on the right of an [AppPickerOption], named by [tooltip] (for
/// example the image icon, Images, for a model that reads images).
final class AppPickerIcon {
  const AppPickerIcon(this.icon, this.tooltip);

  final IconData icon;
  final String tooltip;
}

/// One choice in an [AppOptionPicker]: a [title], an optional [subtitle] and
/// small [icons] on the right (for example what a model can read).
final class AppPickerOption<T> {
  const AppPickerOption({
    required this.value,
    required this.title,
    this.subtitle,
    this.icons = const <AppPickerIcon>[],
    this.searchText,
  });

  final T value;
  final String title;
  final String? subtitle;
  final List<AppPickerIcon> icons;

  /// Extra text the search box also matches, beyond the title and subtitle.
  final String? searchText;

  /// Whether every word of [query] appears in the option, ignoring case.
  bool matches(String query) {
    final String haystack = <String?>[
      title,
      subtitle,
      searchText,
    ].whereType<String>().join(' ').toLowerCase();
    return query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((String word) => word.isNotEmpty)
        .every(haystack.contains);
  }
}

/// A searchable list of choices, for picking from more options than a
/// dropdown can hold (the models a provider offers). The search box filters
/// as you type; tapping a row calls [onSelected].
///
/// Show it in a dialog with [showAppOptionPicker].
final class AppOptionPicker<T> extends StatefulWidget {
  const AppOptionPicker({
    required this.options,
    required this.onSelected,
    this.selected,
    this.searchHint,
    this.emptyMessage,
    this.noMatchMessage,
    this.maxHeight = 360,
    super.key,
  });

  final List<AppPickerOption<T>> options;
  final ValueChanged<T> onSelected;

  /// The current value, drawn with the selected fill.
  final T? selected;
  /// Null uses the translated default text.
  final String? searchHint;
  final String? emptyMessage;
  final String? noMatchMessage;

  /// Height of the list; it scrolls beyond this.
  final double maxHeight;

  /// The height of every row for a given text scaler: a title line and a
  /// subtitle that wraps to two lines (16 + 2 x 16 at scale 1) plus the row's
  /// own 16 dp of padding (8 top + 8 bottom, the AppListRow subtitle spacing).
  /// Scaling the text part keeps large-text settings from overflowing the
  /// fixed row height.
  static double rowExtentFor(TextScaler scaler) => scaler.scale(48) + 16;

  @override
  State<AppOptionPicker<T>> createState() => _AppOptionPickerState<T>();
}

final class _AppOptionPickerState<T> extends State<AppOptionPicker<T>> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<AppPickerOption<T>> shown = <AppPickerOption<T>>[
      for (final AppPickerOption<T> option in widget.options)
        if (_query.trim().isEmpty || option.matches(_query)) option,
    ];
    final double rowExtent = AppOptionPicker.rowExtentFor(
      MediaQuery.textScalerOf(context),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.options.isNotEmpty) ...<Widget>[
          AppSearchField(
            controller: _search,
            hintText: widget.searchHint ?? context.tr('kit.search', 'Search'),
            autofocus: true,
            onChanged: (String value) => setState(() => _query = value),
          ),
          const SizedBox(height: AppSpacing.row),
        ],
        if (widget.options.isEmpty)
          AppEmptyMessage(
            widget.emptyMessage ??
                context.tr('kit.picker.empty', 'Nothing to choose from.'),
          )
        else if (shown.isEmpty)
          AppEmptyMessage(
            widget.noMatchMessage ??
                context.tr(
                  'kit.picker.noMatch',
                  'Nothing matches that search.',
                ),
          )
        else
          // A tight height, not a shrink-wrapped list: a dialog measures its
          // content's intrinsic size, which a shrink-wrapped ListView cannot
          // answer. Fixed row heights make the list exactly as tall as its
          // rows until it reaches [AppOptionPicker.maxHeight].
          SizedBox(
            height: math.min(widget.maxHeight, shown.length * rowExtent),
            child: ListView.builder(
              itemExtent: rowExtent,
              itemCount: shown.length,
              itemBuilder: (BuildContext context, int index) {
                final AppPickerOption<T> option = shown[index];
                return AppListRow(
                  title: option.title,
                  subtitle: option.subtitle,
                  selected: option.value == widget.selected,
                  dense: true,
                  minHeight: rowExtent,
                  onTap: () => widget.onSelected(option.value),
                  trailing: option.icons.isEmpty
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            for (final AppPickerIcon item in option.icons)
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: AppSpacing.control,
                                ),
                                child: Tooltip(
                                  message: item.tooltip,
                                  child: Icon(
                                    item.icon,
                                    size: 16,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                );
              },
            ),
          ),
      ],
    );
  }
}

/// Shows [options] in a dialog with a search box and returns the value the
/// user taps, or null when the dialog is dismissed.
Future<T?> showAppOptionPicker<T>({
  required BuildContext context,
  required String title,
  required List<AppPickerOption<T>> options,
  T? selected,
  String? searchHint,
  String? emptyMessage,
  String? noMatchMessage,
  double width = 460,
}) => showAppDialog<T>(
  context: context,
  builder: (BuildContext context) => AppDialog(
    title: title,
    width: width,
    content: AppOptionPicker<T>(
      options: options,
      selected: selected,
      searchHint: searchHint,
      emptyMessage: emptyMessage,
      noMatchMessage: noMatchMessage,
      onSelected: (T value) => Navigator.of(context).pop(value),
    ),
    actions: <Widget>[
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.tr('kit.cancel', 'Cancel')),
      ),
    ],
  ),
);
