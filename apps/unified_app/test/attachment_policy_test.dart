import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:unified_app/features/chat/attachment_policy.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';

const ModelCapabilities _textOnly = ModelCapabilities(
  vision: false,
  audioInput: false,
);
const ModelCapabilities _vision = ModelCapabilities(vision: true);
const ModelCapabilities _unknown = ModelCapabilities();

String? _check(
  String name,
  String type,
  ModelCapabilities? model, [
  String? modelName,
]) => attachmentProblem(
  fileName: name,
  mediaType: type,
  model: model,
  modelName: modelName,
);

void main() {
  group('attachmentProblem', () {
    test('text and documents are always allowed, whatever the model', () {
      for (final ModelCapabilities? model in <ModelCapabilities?>[
        _textOnly,
        _vision,
        _unknown,
        null,
      ]) {
        expect(_check('a.md', 'text/markdown', model), isNull);
        expect(_check('a.pdf', 'application/pdf', model), isNull);
        expect(_check('a.json', 'application/json', model), isNull);
        expect(_check('a.xlsx', 'application/octet-stream', model), isNull);
      }
    });

    test('an image is refused only when the model is known not to read it', () {
      expect(_check('a.png', 'image/png', _vision), isNull);
      expect(_check('a.png', 'image/png', _unknown), isNull);
      expect(_check('a.png', 'image/png', null), isNull);
      final String? refused = _check(
        'photo.png',
        'image/png',
        _textOnly,
        'Llama 3',
      );
      expect(refused, contains('photo.png'));
      expect(refused, contains('Llama 3 does not read images'));
    });

    test('audio follows the audio flag, not the image flag', () {
      expect(_check('a.wav', 'audio/wav', _vision), isNull); // unknown audio
      expect(
        _check('a.wav', 'audio/wav', const ModelCapabilities(audioInput: true)),
        isNull,
      );
      expect(
        _check(
          'a.png',
          'image/png',
          const ModelCapabilities(audioInput: false),
        ),
        isNull,
      );
    });

    test('audio a model cannot hear is allowed only if it can be '
        'transcribed', () {
      const ModelCapabilities deaf = ModelCapabilities(audioInput: false);
      expect(
        _check('a.wav', 'audio/wav', deaf),
        contains('no speech-to-text model is set up'),
      );
      expect(
        attachmentProblem(
          fileName: 'a.wav',
          mediaType: 'audio/wav',
          model: deaf,
          canTranscribe: true,
        ),
        isNull,
      );
    });

    test('video needs a model that is known to watch it', () {
      const ModelCapabilities readsVideo = ModelCapabilities(videoInput: true);
      expect(_check('clip.mp4', 'video/mp4', readsVideo), isNull);
      for (final ModelCapabilities? model in <ModelCapabilities?>[
        _textOnly,
        _unknown,
        const ModelCapabilities(videoInput: false),
        null,
      ]) {
        expect(
          _check('clip.mp4', 'video/mp4', model, 'Llama 3'),
          contains('Llama 3 does not watch video'),
        );
      }
    });
    test('the message names the model when it has a name, else says so', () {
      expect(
        _check('a.png', 'image/png', _textOnly),
        contains('the selected model does not read images'),
      );
    });
  });

  group('composer model picker', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues(<String, String>{}));

    Future<void> pump(
      WidgetTester tester,
      List<Map<String, dynamic>> models,
      String selected,
    ) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final EngineRepository repository = EngineRepository(
        rest: RestEngineClient(
          baseUri: Uri.parse('http://127.0.0.1:1/api/v1/'),
          token: 't',
          client: MockClient((http.Request request) async {
            if (request.url.path.endsWith('/models')) {
              return http.Response(jsonEncode(models), 200);
            }
            return http.Response('[]', 200);
          }),
        ),
        socket: PeerEngineSocket(
          linkProvider: () async => throw StateError('x'),
        ),
      );
      final EngineLlmProvider provider = EngineLlmProvider(
        repository: repository,
      )..modelId = selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EngineChatPanel(provider: provider, isComposerEnabled: true),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the inputs a model reads beyond text, and nothing for '
        'a text-only model', (tester) async {
      await pump(tester, <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'vis',
          'name': 'Vision model',
          'provider': 'openai',
          'capabilities': <String, dynamic>{
            'vision': true,
            'audioInput': true,
            'inputModes': <String>['text', 'image', 'audio'],
          },
        },
        <String, dynamic>{
          'id': 'plain',
          'name': 'Plain model',
          'provider': 'ollama',
          'capabilities': <String, dynamic>{
            'inputModes': <String>['text'],
          },
        },
      ], 'vis');
      expect(find.text('Vision model'), findsOneWidget);
      expect(
        find.byTooltip('Reads text, images and audio'),
        findsOneWidget,
      ); // Fluent icons, not Material
      // Open the list: both models appear, only the first has input icons.
      await tester.tap(find.text('Vision model'));
      await tester.pumpAndSettle();
      expect(find.text('Plain model'), findsOneWidget);
      expect(find.byTooltip('Reads text, images and audio'), findsWidgets);
      expect(find.byTooltip('Reads text'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an engine that sends no input modes still shows them from the '
        'flags', (tester) async {
      await pump(tester, <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'old',
          'name': 'Old engine model',
          'provider': 'openai',
          'capabilities': <String, dynamic>{'vision': true},
        },
      ], 'old');
      expect(find.byTooltip('Reads text and images'), findsOneWidget);
    });
  });
}
