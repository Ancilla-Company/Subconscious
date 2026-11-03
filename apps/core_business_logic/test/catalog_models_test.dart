import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

RestEngineClient clientWith(
  List<http.Request> seen,
  Object body, {
  int status = 200,
}) => RestEngineClient(
  baseUri: Uri.parse('http://127.0.0.1:1/api/v1/'),
  token: 't',
  client: MockClient((http.Request request) async {
    seen.add(request);
    return http.Response(jsonEncode(body), status);
  }),
);

void main() {
  group('InputMode', () {
    test('text is always first and unknown names are dropped', () {
      expect(InputMode.listFromJson(null), <InputMode>[InputMode.text]);
      expect(
        InputMode.listFromJson(<String>['video', 'nonsense', 'image']),
        <InputMode>[InputMode.text, InputMode.image, InputMode.video],
      );
      expect(
        InputMode.listFromJson(<String>['document', 'audio', 'text']),
        <InputMode>[InputMode.text, InputMode.audio, InputMode.document],
      );
    });

    test('media types map to modes', () {
      expect(InputMode.forMediaType('image/png'), InputMode.image);
      expect(InputMode.forMediaType('audio/wav'), InputMode.audio);
      expect(InputMode.forMediaType('video/mp4; codecs=avc1'), InputMode.video);
      expect(InputMode.forMediaType('text/markdown'), InputMode.text);
      expect(InputMode.forMediaType('application/json'), InputMode.text);
      expect(InputMode.forMediaType('application/pdf'), InputMode.document);
      expect(
        InputMode.forMediaType('application/octet-stream'),
        InputMode.document,
      );
    });
  });

  group('ModelCapabilities', () {
    test('uses the engine\'s input modes when it sends them', () {
      final ModelCapabilities caps = ModelCapabilities.fromJson(
        <String, dynamic>{
          'vision': true,
          'inputModes': <String>['text', 'image', 'document'],
        },
      );
      expect(caps.modes, <InputMode>[
        InputMode.text,
        InputMode.image,
        InputMode.document,
      ]);
      expect(caps.acceptsMediaType('application/pdf'), isTrue);
      expect(caps.acceptsMediaType('video/mp4'), isFalse);
    });

    test('derives modes from the flags for an older engine', () {
      final ModelCapabilities caps = ModelCapabilities.fromJson(
        <String, dynamic>{'vision': true, 'audioInput': true},
      );
      expect(caps.inputModes, isNull);
      expect(caps.modes, <InputMode>[
        InputMode.text,
        InputMode.image,
        InputMode.audio,
      ]);
    });

    test('text is accepted even when nothing is known', () {
      const ModelCapabilities caps = ModelCapabilities();
      expect(caps.modes, <InputMode>[InputMode.text]);
      expect(caps.acceptsMediaType('text/plain'), isTrue);
      expect(caps.acceptsMediaType('image/png'), isFalse);
    });

    test('video and document flags are user-settable', () {
      expect(
        ModelCapabilities.flags,
        containsAll(<String>['video_input', 'file_input']),
      );
    });
  });

  group('catalogue models', () {
    test('providers read the api type and drop unknown ones', () {
      final CatalogProviders providers = CatalogProviders.fromJson(
        <String, dynamic>{
          'version': 'v1',
          'providers': <Map<String, dynamic>>[
            <String, dynamic>{
              'slug': 'anthropic',
              'displayName': 'Anthropic',
              'apiType': 'anthropic',
              'baseUrl': 'https://api.anthropic.com',
              'requiresKey': true,
              'modelCount': 12,
            },
            <String, dynamic>{
              'slug': 'ollama',
              'displayName': 'Ollama',
              'apiType': 'openai',
              'kind': 'local',
              'baseUrl': 'http://localhost:11434/v1',
              'requiresKey': false,
            },
            <String, dynamic>{'slug': 'weird', 'apiType': 'grpc'},
          ],
        },
      );
      expect(
        providers.providers.map((CatalogProvider p) => p.apiType),
        <ApiType?>[ApiType.anthropic, ApiType.openai, null],
      );
      expect(providers.providers[0].modelCount, 12);
      expect(providers.providers[1].requiresKey, isFalse);
      expect(providers.providers[1].usesBaseUrl, isTrue);
      expect(providers.providers[0].usesBaseUrl, isFalse);
      expect(providers.providers[2].displayName, 'weird');
    });

    test('saved provider names find their entry, else the custom one', () {
      final CatalogProviders providers = CatalogProviders.fromJson(
        <String, dynamic>{
          'catalogAvailable': false,
          'providers': <Map<String, dynamic>>[
            <String, dynamic>{
              'slug': 'google',
              'displayName': 'Google Gemini',
              'aliases': <String>['gemini'],
              'apiType': 'google',
            },
            <String, dynamic>{
              'slug': 'together',
              'displayName': 'Together AI',
              'aliases': <String>['together-ai'],
              'apiType': 'openai',
            },
            <String, dynamic>{
              'slug': 'lmstudio',
              'displayName': 'LM Studio',
              'aliases': <String>['lm-studio'],
              'apiType': 'openai',
              'kind': 'local',
            },
            <String, dynamic>{
              'slug': 'custom',
              'displayName': 'Custom',
              'aliases': <String>['openai-compatible'],
              'kind': 'custom',
            },
          ],
        },
      );
      expect(providers.catalogAvailable, isFalse);
      // Names saved by older versions of the settings editor.
      expect(providers.forName('Gemini')?.slug, 'google');
      expect(providers.forName('Together AI')?.slug, 'together');
      expect(providers.forName('lm_studio')?.slug, 'lmstudio');
      expect(providers.forName('LM Studio')?.slug, 'lmstudio');
      expect(providers.forName('Custom')?.isCustom, isTrue);
      // An unrecognised name is treated as a custom endpoint, not dropped.
      expect(providers.forName('Some gateway')?.isCustom, isTrue);
      expect(providers.forName('Some gateway')?.usesBaseUrl, isTrue);
      expect(providers.forName('Ollama')?.isCustom, isTrue);
    });

    test('a model label shows the name and the id', () {
      expect(
        const CatalogModel(id: 'gpt-4.1', displayName: 'GPT-4.1').label,
        'GPT-4.1  ·  gpt-4.1',
      );
      expect(const CatalogModel(id: 'llama3').label, 'llama3');
      expect(const CatalogModel(id: 'x', displayName: 'x').label, 'x');
    });

    test('custom endpoints offer only the two protocols that take a URL', () {
      expect(ApiType.custom, <ApiType>[ApiType.openai, ApiType.anthropic]);
    });
  });

  group('RestEngineClient catalogue calls', () {
    test('listCatalogModels sends the query and one input per mode', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, <String, dynamic>{
        'total': 1,
        'models': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'gpt-4.1',
            'displayName': 'GPT-4.1',
            'inputModes': <String>['text', 'image'],
            'contextWindow': 128000,
          },
        ],
      });
      final CatalogModels models = await client.listCatalogModels(
        'openai',
        query: ' gpt ',
        inputModes: <InputMode>[
          InputMode.text,
          InputMode.image,
          InputMode.video,
        ],
      );
      final Uri url = seen.single.url;
      expect(url.path, '/api/v1/catalog/providers/openai/models');
      expect(url.queryParametersAll['q'], <String>['gpt']);
      // Text is every model's input, so it is never sent as a filter.
      expect(url.queryParametersAll['input'], <String>['image', 'video']);
      expect(models.models.single.accepts(InputMode.image), isTrue);
      expect(models.models.single.contextWindow, 128000);
    });

    test(
      'listCatalogModels omits empty filters and escapes the slug',
      () async {
        final List<http.Request> seen = <http.Request>[];
        final RestEngineClient client = clientWith(seen, <String, dynamic>{
          'models': <Object>[],
        });
        await client.listCatalogModels('a/b');
        expect(seen.single.url.query, isEmpty);
        expect(seen.single.url.path, isNot(contains('a/b')));
      },
    );

    test(
      'probeModelEndpoint sends the key once and reads the models',
      () async {
        final List<http.Request> seen = <http.Request>[];
        final RestEngineClient client = clientWith(seen, <String, dynamic>{
          'source': 'endpoint',
          'total': 2,
          'models': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'llama-3',
              'inputModes': <String>['text'],
              'matched': true,
            },
            <String, dynamic>{'id': 'mine', 'matched': false},
          ],
        });
        final CatalogModels result = await client.probeModelEndpoint(
          apiType: ApiType.openai,
          baseUrl: ' https://host/v1 ',
          apiKey: 'sekret',
        );
        expect(seen.single.method, 'POST');
        expect(seen.single.url.path, '/api/v1/catalog/probe');
        expect(jsonDecode(seen.single.body), <String, dynamic>{
          'apiType': 'openai',
          'baseUrl': 'https://host/v1',
          'apiKey': 'sekret',
        });
        expect(result.fromEndpoint, isTrue);
        expect(result.models.map((CatalogModel m) => m.matched), <bool>[
          true,
          false,
        ]);
        expect(result.models[1].inputModes, <InputMode>[InputMode.text]);
      },
    );

    test('probe reuses a stored key when none is typed', () async {
      final List<http.Request> seen = <http.Request>[];
      final RestEngineClient client = clientWith(seen, <String, dynamic>{
        'models': <Object>[],
      });
      await client.probeModelEndpoint(
        apiType: ApiType.anthropic,
        apiKey: '',
        modelConfigId: 'cfg-1',
      );
      expect(jsonDecode(seen.single.body), <String, dynamic>{
        'apiType': 'anthropic',
        'modelConfigId': 'cfg-1',
      });
    });

    test('an engine error surfaces as an exception', () async {
      final RestEngineClient client = clientWith(
        <http.Request>[],
        <String, dynamic>{'error': 'The model catalogue is unavailable.'},
        status: 503,
      );
      expect(client.listCatalogProviders(), throwsA(isA<Exception>()));
    });
  });

  group('model configuration api type', () {
    test('is read from the engine and sent only when set', () {
      final ModelConfiguration saved = ModelConfiguration.fromJson(
        <String, dynamic>{
          'id': 'm1',
          'provider': 'My gateway',
          'model': 'x',
          'apiType': 'anthropic',
        },
      );
      expect(saved.apiType, ApiType.anthropic);
      expect(
        const ModelConfigurationRequest(provider: 'p', model: 'm').toJson(),
        isNot(contains('apiType')),
      );
      expect(
        const ModelConfigurationRequest(
          provider: 'p',
          model: 'm',
          apiType: ApiType.openai,
        ).toJson()['apiType'],
        'openai',
      );
    });

    test('clearApiType sends an empty value so the provider decides again', () {
      expect(
        const ModelConfigurationRequest(
          provider: 'p',
          model: 'm',
          clearApiType: true,
        ).toJson()['apiType'],
        '',
      );
    });
  });
}
