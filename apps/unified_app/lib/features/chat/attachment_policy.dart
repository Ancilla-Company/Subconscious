import 'package:core_business_logic/core_business_logic.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';


/// Why [fileName] cannot be attached to a message for [model], or null when
/// it can.
///
/// The rules follow what the engine does with an attachment:
///
/// * Text and documents (PDF, Word, Excel, PowerPoint) are read by the engine
///   itself, so any model gets them.
/// * Images are passed to the model, so they are refused only when the engine
///   knows the model does not see them. A model it knows nothing about keeps
///   the attach control, so this check never takes away something that
///   worked before.
/// * Audio goes to a model that hears it. Otherwise the engine turns it into
///   text with a speech-to-text model, so it is refused only when the model
///   is known not to hear and there is no [canTranscribe] model to do that.
/// * Video is passed on only to a model known to watch it.
String? attachmentProblem({
  required String fileName,
  required String mediaType,
  required ModelCapabilities? model,
  String? modelName,
  bool canTranscribe = false,
}) {
  final InputMode mode = InputMode.forMediaType(mediaType);
  final String who = modelName ?? trs('chat.attach.selectedModel', 'the selected model');
  switch (mode) {
    case InputMode.text:
    case InputMode.document:
      return null;
    case InputMode.video:
      if (model?.videoInput == true) return null;
      return trs(
        'chat.attach.noVideo',
        '{file}: {model} does not watch video. Pick a model that does, '
            'or attach a text, document or audio file.',
        args: <String, Object?>{'file': fileName, 'model': who},
      );
    case InputMode.audio:
      if (model?.audioInput != false || canTranscribe) return null;
      return trs(
        'chat.attach.noAudio',
        '{file}: {model} does not listen to audio and no speech-to-text '
            'model is set up. Add one in Settings, or pick a model that does.',
        args: <String, Object?>{'file': fileName, 'model': who},
      );
    case InputMode.image:
      if (model?.vision != false) return null;
      return trs(
        'chat.attach.noImage',
        '{file}: {model} does not read images. Pick a model that does, '
            'or attach a text or document file.',
        args: <String, Object?>{'file': fileName, 'model': who},
      );

  }
}
