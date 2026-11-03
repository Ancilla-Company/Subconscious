/// What the model catalogue says about providers and models.
///
/// The engine proxies the catalogue, adds the API type each provider needs and
/// reports every model's input modes. These classes only read that JSON.
library;

/// A kind of input a model reads. Text is always supported.
enum InputMode {
  text('text', 'Text'),
  image('image', 'Images'),
  audio('audio', 'Audio'),
  video('video', 'Video'),
  document('document', 'Documents');

  const InputMode(this.wire, this.label);

  /// The name the engine uses for this mode.
  final String wire;
  final String label;

  static InputMode? fromWire(Object? value) {
    for (final InputMode mode in InputMode.values) {
      if (mode.wire == value) return mode;
    }
    return null;
  }

  /// Parses a list of wire names. Unknown names are dropped, and text is
  /// always first because every model reads text.
  static List<InputMode> listFromJson(Object? value) {
    final Set<InputMode> modes = <InputMode>{InputMode.text};
    if (value is List) {
      for (final Object? item in value) {
        final InputMode? mode = fromWire(item);
        if (mode != null) modes.add(mode);
      }
    }
    return InputMode.values.where(modes.contains).toList(growable: false);
  }

  /// The mode a media type belongs to; text-like types are plain text.
  static InputMode forMediaType(String mediaType) {
    final String kind = mediaType.split(';').first.trim().toLowerCase();
    if (kind.startsWith('image/')) return InputMode.image;
    if (kind.startsWith('audio/')) return InputMode.audio;
    if (kind.startsWith('video/')) return InputMode.video;
    if (kind.startsWith('text/') ||
        kind == 'application/json' ||
        kind == 'application/xml') {
      return InputMode.text;
    }
    return InputMode.document;
  }
}

/// The wire protocol of an endpoint. It decides which client the engine uses.
enum ApiType {
  openai('openai', 'OpenAI compatible'),
  anthropic('anthropic', 'Anthropic compatible'),
  google('google', 'Google Gemini'),
  groq('groq', 'Groq'),
  mistral('mistral', 'Mistral'),
  cohere('cohere', 'Cohere'),
  bedrock('bedrock', 'Amazon Bedrock');

  const ApiType(this.wire, this.label);

  final String wire;
  final String label;

  /// The types a user can pick for an endpoint the catalogue does not know:
  /// they need a base URL, which only these two protocols accept.
  static const List<ApiType> custom = <ApiType>[
    ApiType.openai,
    ApiType.anthropic,
  ];

  static ApiType? fromWire(Object? value) {
    for (final ApiType type in ApiType.values) {
      if (type.wire == value) return type;
    }
    return null;
  }
}

/// A provider the catalogue lists.
final class CatalogProvider {
  const CatalogProvider({
    required this.slug,
    required this.displayName,
    this.aliases = const <String>[],
    this.apiType,
    this.kind,
    this.baseUrl,
    this.requiresKey = true,
    this.docsUrl,
    this.modelCount = 0,
    this.inCatalog = false,
  });

  final String slug;
  final String displayName;

  /// Other names a saved configuration may use for this provider.
  final List<String> aliases;

  /// Null when the user must choose it (the custom entry) or the engine has
  /// no client for the provider's protocol.
  final ApiType? apiType;
  final String? kind;
  final String? baseUrl;
  final bool requiresKey;
  final String? docsUrl;
  final int modelCount;

  /// Whether the model catalogue lists this provider's models. When false the
  /// model name is typed by hand or read from the provider's own endpoint.
  final bool inCatalog;

  /// The custom entry: the user picks the API type and supplies the URL.
  bool get isCustom => kind == 'custom';

  /// Whether the user supplies the endpoint: the custom entry and local
  /// runtimes such as Ollama.
  bool get usesBaseUrl => isCustom || baseUrl == null || kind == 'local';

  /// Lower-cased with every run of other characters turned into one dash, so
  /// "LM Studio", "lm_studio" and "lmstudio" style names compare equal. This
  /// is the engine's rule (`model_providers.normalize`).
  static String normalize(String name) => name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');

  /// Whether a provider name saved in a configuration refers to this entry.
  bool matches(String name) {
    final String wanted = normalize(name);
    return wanted == normalize(slug) ||
        wanted == normalize(displayName) ||
        aliases.any((String alias) => normalize(alias) == wanted);
  }

  factory CatalogProvider.fromJson(Map<String, dynamic> json) =>
      CatalogProvider(
        slug: json['slug'] as String,
        displayName: (json['displayName'] as String?) ?? json['slug'] as String,
        aliases: <String>[
          for (final Object? alias
              in json['aliases'] as List? ?? const <Object?>[])
            if (alias is String) alias,
        ],
        apiType: ApiType.fromWire(json['apiType']),
        kind: json['kind'] as String?,
        baseUrl: json['baseUrl'] as String?,
        requiresKey: json['requiresKey'] as bool? ?? true,
        docsUrl: json['docsUrl'] as String?,
        modelCount: (json['modelCount'] as num?)?.toInt() ?? 0,
        inCatalog: json['inCatalog'] as bool? ?? false,
      );
}

/// A model a provider offers, or an endpoint reports.
final class CatalogModel {
  const CatalogModel({
    required this.id,
    this.displayName,
    this.modelType,
    this.inputModes = const <InputMode>[InputMode.text],
    this.contextWindow,
    this.maxOutputTokens,
    this.toolCalling,
    this.matched = true,
  });

  /// The id to send to the provider.
  final String id;
  final String? displayName;
  final String? modelType;
  final List<InputMode> inputModes;
  final int? contextWindow;
  final int? maxOutputTokens;
  final bool? toolCalling;

  /// False for a model an endpoint lists that the catalogue does not know, so
  /// its input modes are a guess (text only).
  final bool matched;

  String get label {
    final String? name = displayName?.trim();
    return name == null || name.isEmpty || name == id ? id : '$name  ·  $id';
  }

  bool accepts(InputMode mode) => inputModes.contains(mode);

  factory CatalogModel.fromJson(Map<String, dynamic> json) => CatalogModel(
    id: json['id'] as String,
    displayName: json['displayName'] as String?,
    modelType: json['modelType'] as String?,
    inputModes: InputMode.listFromJson(json['inputModes']),
    contextWindow: (json['contextWindow'] as num?)?.toInt(),
    maxOutputTokens: (json['maxOutputTokens'] as num?)?.toInt(),
    toolCalling: json['toolCalling'] as bool?,
    matched: json['matched'] as bool? ?? true,
  );
}

/// The providers a model can be configured for.
final class CatalogProviders {
  const CatalogProviders({
    required this.providers,
    this.version,
    this.catalogAvailable = true,
  });

  final List<CatalogProvider> providers;
  final String? version;

  /// False when the server's catalogue could not be reached. The list then
  /// holds only the providers the engine knows itself.
  final bool catalogAvailable;

  /// The entry a saved provider name refers to, or the custom entry.
  CatalogProvider? forName(String name) {
    for (final CatalogProvider provider in providers) {
      if (provider.matches(name)) return provider;
    }
    for (final CatalogProvider provider in providers) {
      if (provider.isCustom) return provider;
    }
    return null;
  }

  factory CatalogProviders.fromJson(Map<String, dynamic> json) =>
      CatalogProviders(
        version: json['version'] as String?,
        catalogAvailable: json['catalogAvailable'] as bool? ?? true,
        providers: <CatalogProvider>[
          for (final Object? item
              in json['providers'] as List? ?? const <Object?>[])
            if (item is Map)
              CatalogProvider.fromJson(item.cast<String, dynamic>()),
        ],
      );
}

/// A page of models for one provider, or from probing an endpoint.
final class CatalogModels {
  const CatalogModels({
    required this.models,
    this.total = 0,
    this.fromEndpoint = false,
  });

  final List<CatalogModel> models;
  final int total;

  /// True when the list came from the user's own endpoint.
  final bool fromEndpoint;

  factory CatalogModels.fromJson(Map<String, dynamic> json) => CatalogModels(
    total: (json['total'] as num?)?.toInt() ?? 0,
    fromEndpoint: json['source'] == 'endpoint',
    models: <CatalogModel>[
      for (final Object? item in json['models'] as List? ?? const <Object?>[])
        if (item is Map) CatalogModel.fromJson(item.cast<String, dynamic>()),
    ],
  );
}
