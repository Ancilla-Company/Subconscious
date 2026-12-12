import 'package:core_business_logic/core_business_logic.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// The icon for an input a model reads. One mapping for the model picker in
/// the composer, the model list in settings and the "reads" summary, so a
/// mode looks the same everywhere.
IconData inputModeIcon(InputMode mode) => switch (mode) {
  InputMode.text => FluentIcons.text_t_20_regular,
  InputMode.image => FluentIcons.image_20_regular,
  InputMode.audio => FluentIcons.mic_20_regular,
  InputMode.video => FluentIcons.video_20_regular,
  InputMode.document => FluentIcons.document_20_regular,
};

/// "text, images and audio" for a list of inputs.
String inputModeSentence(List<InputMode> modes) {
  final List<String> names = <String>[
    for (final InputMode mode in modes) mode.label.toLowerCase(),
  ];
  if (names.length < 2) return names.join();
  return trs(
    'chat.inputModes.and',
    '{list} and {last}',
    args: <String, Object?>{
      'list': names.sublist(0, names.length - 1).join(', '),
      'last': names.last,
    },
  );

}

/// The inputs beyond text, as picker icons. Text is every model's input, so a
/// text-only model has none.
List<AppPickerIcon> inputModePickerIcons(
  List<InputMode> modes,
) => <AppPickerIcon>[
  for (final InputMode mode in modes)
    if (mode != InputMode.text) AppPickerIcon(inputModeIcon(mode), mode.label),
];
