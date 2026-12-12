import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../../localization/language_controller.dart';

/// A language file the user picked: its file name and text.
typedef PickedLanguageFile = ({String name, String text});

/// Asks the user for a language file (a JSON file); null when cancelled.
typedef LanguageFilePicker = Future<PickedLanguageFile?> Function();

Future<PickedLanguageFile?> _pickWithFileSelector() async {
  const file_selector.XTypeGroup group = file_selector.XTypeGroup(
    extensions: <String>['json'],
  );
  final file_selector.XFile? file = await file_selector.openFile(
    acceptedTypeGroups: <file_selector.XTypeGroup>[group],
  );
  if (file == null) return null;
  return (name: file.name, text: await file.readAsString());
}

/// Settings > General > Language: the language every device follows. The
/// engine owns the packs, so the list and the folder are the engine host's;
/// choosing one sets it engine-wide. Refreshes when it opens, and on Rescan.
final class LanguageSetting extends StatefulWidget {
  const LanguageSetting({this.pickFile, super.key});

  /// Replaces the file dialog (tests).
  final LanguageFilePicker? pickFile;

  @override
  State<LanguageSetting> createState() => _LanguageSettingState();
}

final class _LanguageSettingState extends State<LanguageSetting> {
  bool _refreshed = false;
  String? _uploadError;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_refreshed) return;
    final LanguageController? languages = LanguageControllerScope.maybeOf(
      context,
    );
    if (languages == null) return;
    _refreshed = true;
    unawaited(languages.refresh());
  }

  Future<void> _addFile(LanguageController languages) async {
    setState(() => _uploadError = null);
    final PickedLanguageFile? picked = await (widget.pickFile ??
        _pickWithFileSelector)();
    if (picked == null) return;
    final String lower = picked.name.toLowerCase();
    final String code = lower.endsWith('.json')
        ? picked.name.substring(0, picked.name.length - '.json'.length)
        : picked.name;
    String? problem;
    try {
      final Object? decoded = jsonDecode(picked.text);
      if (decoded is Map<String, dynamic>) {
        problem = await languages.upload(code, decoded);
      } else {
        problem = trs(
          'settings.language.notObject',
          'That file is not a language file.',
        );
      }
    } on FormatException {
      problem = trs(
        'settings.language.notJson',
        'That file is not valid JSON.',
      );
    }
    if (mounted) setState(() => _uploadError = problem);
  }

  @override
  Widget build(BuildContext context) {
    final LanguageController? languages = LanguageControllerScope.maybeOf(
      context,
    );
    if (languages == null) return const SizedBox.shrink();
    final List<LanguageChoice> choices = languages.choices(
      systemLabel: context.tr('settings.language.system', 'System default'),
    );
    LanguageChoice current = choices.first;
    for (final LanguageChoice choice in choices) {
      if (choice.code.toLowerCase() == languages.setting.toLowerCase()) {
        current = choice;
      }
    }
    final String? folder = languages.folder;
    final Object? failure = _uploadError ?? languages.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppDropdown(
          key: const ValueKey<String>('language-picker'),
          label: context.tr('settings.language.label', 'Language'),
          value: current.label,
          options: <String>[for (final LanguageChoice c in choices) c.label],
          enabled: languages.isOnline,
          onChanged: (String label) {
            final LanguageChoice picked = choices.firstWhere(
              (LanguageChoice c) => c.label == label,
              orElse: () => choices.first,
            );
            unawaited(languages.select(picked.code));
          },
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Text(
            folder == null
                ? context.tr(
                    'settings.language.offline',
                    'Connect to the engine to change the language. It applies '
                        'to every device.',
                  )
                : context.tr(
                    'settings.language.help',
                    'The language applies to every device that uses this '
                        'engine. To add one, copy en.template.json in {folder} '
                        'on the engine computer to a new name such as '
                        'fr.json, translate the texts, then choose Rescan. '
                        'Or choose a finished file with Add language file. '
                        'Missing texts stay in English.',
                    args: <String, Object?>{'folder': folder},
                  ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        if (failure != null) AppFormError(error: failure),
        if (languages.isOnline)
          AppButtonRow(
            children: <Widget>[
              OutlinedButton(
                key: const ValueKey<String>('language-rescan'),
                onPressed: () => unawaited(languages.rescan()),
                child: Text(
                  context.tr('settings.language.rescan', 'Rescan languages'),
                ),
              ),
              OutlinedButton(
                key: const ValueKey<String>('language-add'),
                onPressed: () => unawaited(_addFile(languages)),
                child: Text(
                  context.tr(
                    'settings.language.add',
                    'Add language file…',
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}
