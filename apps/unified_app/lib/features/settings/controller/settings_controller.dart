import 'dart:async';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart'
    show AppCustomTheme, AppFloatingSide;
import 'package:url_launcher/url_launcher.dart';

import '../../../app_client.dart';

enum MainPanelDestination {
  utility,
  workspace,
  agent,
  files,
  plugins,
  settings,
}

enum SettingsPage {
  general,
  models,
  tools,
  connections,
  skills,
  plugins,
  account,
  about,
}

enum AppLightingMode { device, light, dark }

enum AppAccentTheme { device, neutral, blue, purple, green, orange, red }

enum DashboardSidebarPosition { left, right }

enum DashboardPanel { context, chat, main }

typedef EngineRepositoryProvider = EngineRepository? Function();

/// What the user pasted to finish an OAuth sign-in: exactly one of
/// [redirectUrl] or [code] is set.
typedef OAuthPaste = ({String? redirectUrl, String? code, String? state});

/// Reads a pasted full address (sent as is), a `code=...&state=...` query or a
/// bare code. Null when [pasted] is empty.
OAuthPaste? parseOAuthPaste(String pasted) {
  final String text = pasted.trim();
  if (text.isEmpty) return null;
  if (text.contains('://')) return (redirectUrl: text, code: null, state: null);
  if (text.contains('code=')) {
    try {
      final Map<String, String> query = Uri.splitQueryString(
        text.startsWith('?') ? text.substring(1) : text,
      );
      final String? code = query['code'];
      if (code != null && code.isNotEmpty) {
        return (redirectUrl: null, code: code, state: query['state']);
      }
    } on FormatException {
      // Not a query string after all: treat it as the code itself.
    }
  }
  return (redirectUrl: null, code: text, state: null);
}

Future<bool> _openExternally(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

final class DashboardSettingsController extends ChangeNotifier {
  DashboardSettingsController({
    required this.repositoryProvider,
    this.urlLauncher = _openExternally,
  });

  /// Opens a web page outside the app (OAuth sign-in); returns whether it
  /// was opened.
  final Future<bool> Function(Uri uri) urlLauncher;

  static const Duration requestTimeout = Duration(seconds: 5);

  /// Installing a plugin may download and extract a zip, so it gets a longer
  /// budget than an ordinary request.
  static const Duration installTimeout = Duration(seconds: 60);

  /// Settings are scoped to this client's form factor (`desktop`, `web`,
  /// `mobile`, `browser`), so each surface keeps its own theme, layout and
  /// drafts instead of sharing one `flutter` scope across every client.
  static String get settingsClient => AppClient.formFactor;
  static const String modeKey = 'mode';
  static const String colourThemeKey = 'colour_theme';

  // The UI language is not a client setting: it is the engine-wide `language`
  // setting, owned by the engine and followed through LanguageController.
  static const String sidebarPositionKey = 'sidebar_position';
  static const String panelConfigurationKey = 'panel_configuration';
  static const String voiceButtonKey = 'voice_button';
  static const String voiceButtonSideKey = 'voice_button_side';

  /// Engine-wide (no client scope): the engine reads it for every turn. How many
  /// times a failing tool call is retried before the model gets an error result.
  /// Reaching it never stops the agent; the model decides what to do next.
  static const String toolRetryLimitKey = 'tool_retry_limit';
  static const int defaultToolRetryLimit = 3;
  static const int maxToolRetryLimit = 10;

  /// The tool retry limit as stored on the engine (default until loaded).
  int toolRetryLimit = defaultToolRetryLimit;
  Object? toolRetryLimitError;

  /// Engine-wide (no client scope): the custom colour themes, as
  /// `{"themes": [...]}`. Written only by the assistant's `theme_*` tools;
  /// the engine sends `ui.themes.changed` when it changes.
  static const String customThemesKey = 'custom_themes';

  /// Client-scoped borders switch: `Show`, `Hide`, or `Theme` (missing) to
  /// follow the active theme. Set by the assistant's `theme_set_borders`.
  static const String bordersKey = 'borders';

  /// `colour_theme` values that select a custom theme start with this.
  static const String customThemePrefix = AppCustomTheme.settingPrefix;

  /// The themes the General settings picker lists, in order.
  static const List<String> builtInColourThemes = <String>[
    'Device',
    'Default',
    'Blue',
    'Purple',
    'Green',
    'Orange',
    'Red',
  ];

  /// The saved custom themes (empty until loaded).
  List<AppCustomTheme> customThemes = const <AppCustomTheme>[];

  final EngineRepositoryProvider repositoryProvider;
  final Map<String, int> _generalUpdateVersions = <String, int>{};
  int _generalLoadVersion = 0;

  MainPanelDestination destination = MainPanelDestination.utility;
  SettingsPage activePage = SettingsPage.general;
  Map<String, String> generalSettings = const <String, String>{};
  List<ModelConfiguration> modelConfigurations = const <ModelConfiguration>[];
  List<ToolRegistryEntry> tools = const <ToolRegistryEntry>[];
  bool isLoadingGeneral = false;
  bool hasLoadedGeneralSettings = false;
  bool isLoadingModels = false;
  bool isLoadingTools = false;

  /// Linked accounts (Settings > Connections) and the known services to link.
  List<ConnectionEntry> connections = const <ConnectionEntry>[];
  List<ConnectionProvider> connectionProviders = const <ConnectionProvider>[];
  bool isLoadingConnections = false;
  Object? connectionsError;
  List<SkillEntry> skills = const <SkillEntry>[];
  bool isLoadingSkills = false;
  Object? skillsError;
  List<PluginEntry> plugins = const <PluginEntry>[];
  bool isLoadingPlugins = false;
  Object? pluginsError;

  /// True once a plugin list has loaded successfully at least once. Lets the
  /// dashboard distinguish "no plugins installed" from "not loaded yet".
  bool hasLoadedPlugins = false;
  Future<void>? _pluginsLoad;

  /// Last connection-test result per tool uuid, and the tests in flight.
  final Map<String, ToolTestResult> toolTestResults =
      <String, ToolTestResult>{};
  final Set<String> testingToolUuids = <String>{};
  Object? generalError;
  Object? modelsError;
  Object? toolsError;

  AppLightingMode get lightingMode =>
      switch (generalSettings[modeKey]?.toLowerCase()) {
        'device' => AppLightingMode.device,
        'dark' => AppLightingMode.dark,
        _ => AppLightingMode.light,
      };

  AppAccentTheme get accentTheme =>
      switch (generalSettings[colourThemeKey]?.toLowerCase()) {
        'device' => AppAccentTheme.device,
        'blue' => AppAccentTheme.blue,
        'purple' => AppAccentTheme.purple,
        'green' => AppAccentTheme.green,
        'orange' => AppAccentTheme.orange,
        'red' => AppAccentTheme.red,
        _ => AppAccentTheme.neutral, // 'default', missing, or unrecognised
      };

  DashboardSidebarPosition get sidebarPosition =>
      generalSettings[sidebarPositionKey]?.toLowerCase() == 'right'
      ? DashboardSidebarPosition.right
      : DashboardSidebarPosition.left;

  /// Whether the floating hold-to-talk button is switched on (mobile only;
  /// off until the user turns it on).
  bool get voiceButtonEnabled =>
      generalSettings[voiceButtonKey]?.toLowerCase() == 'true';

  AppFloatingSide get voiceButtonSide =>
      generalSettings[voiceButtonSideKey]?.toLowerCase() == 'left'
      ? AppFloatingSide.left
      : AppFloatingSide.right;

  String get voiceButtonSideValue =>
      voiceButtonSide == AppFloatingSide.left ? 'Left' : 'Right';

  List<DashboardPanel> get panelOrder =>
      switch (_normalizedGeneralValue(panelConfigurationKey)) {
        'contextchatmain' => const <DashboardPanel>[
          DashboardPanel.context,
          DashboardPanel.chat,
          DashboardPanel.main,
        ],
        'chatcontextmain' => const <DashboardPanel>[
          DashboardPanel.chat,
          DashboardPanel.context,
          DashboardPanel.main,
        ],
        'contextmainchat' => const <DashboardPanel>[
          DashboardPanel.context,
          DashboardPanel.main,
          DashboardPanel.chat,
        ],
        'maincontextchat' => const <DashboardPanel>[
          DashboardPanel.main,
          DashboardPanel.context,
          DashboardPanel.chat,
        ],
        'mainchatcontext' => const <DashboardPanel>[
          DashboardPanel.main,
          DashboardPanel.chat,
          DashboardPanel.context,
        ],
        _ => const <DashboardPanel>[
          DashboardPanel.chat,
          DashboardPanel.main,
          DashboardPanel.context,
        ],
      };

  String get modeValue => switch (lightingMode) {
    AppLightingMode.device => 'Device',
    AppLightingMode.light => 'Light',
    AppLightingMode.dark => 'Dark',
  };

  /// The custom theme selected here (`colour_theme` is `custom:<id>`), or
  /// null. A selected theme that was deleted (or is not loaded) is null, so
  /// the app falls back to the Default theme.
  AppCustomTheme? get activeCustomTheme {
    final String? value = generalSettings[colourThemeKey];
    if (value == null || !value.startsWith(AppCustomTheme.settingPrefix)) {
      return null;
    }
    final String id = value.substring(AppCustomTheme.settingPrefix.length);
    for (final AppCustomTheme theme in customThemes) {
      if (theme.id == id) return theme;
    }
    return null;
  }

  /// The global borders switch: true shows, false hides, null follows the
  /// active theme.
  bool? get bordersOverride =>
      switch (generalSettings[bordersKey]?.toLowerCase()) {
        'show' => true,
        'hide' => false,
        _ => null,
      };

  /// Every theme the picker offers: built-in, then custom by name.
  List<String> get colourThemeOptions => <String>[
    ...builtInColourThemes,
    for (final AppCustomTheme theme in customThemes)
      if (!builtInColourThemes.contains(theme.name)) theme.name,
  ];

  /// Selects a picker entry: a built-in name, or a custom theme's name.
  Future<void> selectColourTheme(String label) {
    for (final AppCustomTheme theme in customThemes) {
      if (theme.name == label && !builtInColourThemes.contains(label)) {
        return updateGeneralSetting(colourThemeKey, theme.settingValue);
      }
    }
    return updateGeneralSetting(colourThemeKey, label);
  }

  /// Reads the engine-wide custom themes. Keeps the current list when the
  /// engine cannot be read.
  Future<void> loadCustomThemes() async {
    try {
      final List<EngineSetting> rows = await _client
          .getSettings(key: customThemesKey)
          .timeout(requestTimeout);
      String? raw;
      for (final EngineSetting row in rows) {
        if (row.client == null && row.tag == null) raw = row.value;
      }
      customThemes = AppCustomTheme.listFromSetting(raw);
      notifyListeners();
    } on Object catch (error) {
      debugPrint('Could not load the custom themes: $error');
    }
  }

  String get colourThemeValue => switch (accentTheme) {
    _ when activeCustomTheme != null => activeCustomTheme!.name,
    AppAccentTheme.device => 'Device',
    AppAccentTheme.neutral => 'Default',
    AppAccentTheme.blue => 'Blue',
    AppAccentTheme.purple => 'Purple',
    AppAccentTheme.green => 'Green',
    AppAccentTheme.orange => 'Orange',
    AppAccentTheme.red => 'Red',
  };

  String get sidebarPositionValue =>
      sidebarPosition == DashboardSidebarPosition.right ? 'Right' : 'Left';

  String get panelConfigurationValue => panelOrder
      .map(
        (DashboardPanel panel) => switch (panel) {
          DashboardPanel.context => 'Context',
          DashboardPanel.chat => 'Chat',
          DashboardPanel.main => 'Main',
        },
      )
      .join(' · ');

  String generalValue(String key, String fallback) =>
      generalSettings[key] ?? fallback;

  String _normalizedGeneralValue(String key) => (generalSettings[key] ?? '')
      .toLowerCase()
      .replaceAll(RegExp('[^a-z]'), '');

  void showUtility() {
    destination = MainPanelDestination.utility;
    notifyListeners();
  }

  void showWorkspace() {
    destination = MainPanelDestination.workspace;
    notifyListeners();
  }

  void showAgent() {
    destination = MainPanelDestination.agent;
    notifyListeners();
  }

  void showFiles() {
    destination = MainPanelDestination.files;
    notifyListeners();
  }

  void showPlugins() {
    destination = MainPanelDestination.plugins;
    notifyListeners();
  }

  void showSettings() => openSettingsPage(activePage);

  void openSettingsPage(SettingsPage page) {
    activePage = page;
    destination = MainPanelDestination.settings;
    notifyListeners();
    switch (page) {
      case SettingsPage.general:
        unawaited(loadGeneralSettings());
      case SettingsPage.models:
        unawaited(loadModelConfigurations());
        unawaited(loadLocalSpeech());
        unawaited(loadMeetingNotes());
        unawaited(loadDictationShortcut());
      case SettingsPage.tools:
        unawaited(loadTools());
      case SettingsPage.connections:
        unawaited(loadConnections());
      case SettingsPage.skills:
        unawaited(loadSkills());
      case SettingsPage.plugins:
        unawaited(loadPlugins());
      case SettingsPage.account:
      case SettingsPage.about:
        break;
    }
  }

  /// Changes made while the engine was away; sent after the next load.
  final Map<String, String> _pendingGeneral = <String, String>{};

  bool get hasPendingGeneral => _pendingGeneral.isNotEmpty;

  /// Reloads the general settings after a failure (the Retry button).
  Future<void> retryGeneral() => loadGeneralSettings(force: true);

  /// [silent] loads (background reconnects) show no progress and notify only
  /// when the outcome changes, so the page does not flicker.
  Future<void> loadGeneralSettings({
    bool force = false,
    bool silent = false,
  }) async {
    if ((isLoadingGeneral || hasLoadedGeneralSettings) && !force) return;
    final int version = ++_generalLoadVersion;
    final Map<String, int> updateVersionsAtStart = Map<String, int>.of(
      _generalUpdateVersions,
    );
    final Object? errorAtStart = generalError;
    if (force) hasLoadedGeneralSettings = false;
    if (!silent) {
      isLoadingGeneral = true;
      generalError = null;
      notifyListeners();
    }
    try {
      final List<EngineSetting> loaded = await _client
          .getSettings(client: settingsClient)
          .timeout(requestTimeout);
      if (version != _generalLoadVersion) return;
      final Map<String, String> loadedSettings = <String, String>{
        for (final EngineSetting setting in loaded) setting.key: setting.value,
      };
      for (final MapEntry<String, int> update
          in _generalUpdateVersions.entries) {
        if (update.value == updateVersionsAtStart[update.key]) continue;
        final String? currentValue = generalSettings[update.key];
        if (currentValue != null) loadedSettings[update.key] = currentValue;
      }
      loadedSettings.addAll(_pendingGeneral);
      generalSettings = loadedSettings;
      hasLoadedGeneralSettings = true;
      generalError = null;
      await _flushPendingGeneral();
      await _loadToolRetryLimit();
      await loadCustomThemes();
    } on Object catch (error) {
      if (version == _generalLoadVersion) generalError = error;
    } finally {
      if (version == _generalLoadVersion) {
        final bool wasLoading = isLoadingGeneral;
        isLoadingGeneral = false;
        if (!silent ||
            wasLoading ||
            hasLoadedGeneralSettings ||
            '$errorAtStart' != '$generalError') {
          notifyListeners();
        }
      }
    }
  }

  Future<void> _flushPendingGeneral() async {
    if (_pendingGeneral.isEmpty) return;
    final Map<String, String> sending = Map<String, String>.of(_pendingGeneral);
    try {
      await _client
          .putSettings(<EngineSetting>[
            for (final MapEntry<String, String> entry in sending.entries)
              EngineSetting(
                key: entry.key,
                value: entry.value,
                client: settingsClient,
              ),
          ])
          .timeout(requestTimeout);
      for (final MapEntry<String, String> entry in sending.entries) {
        if (_pendingGeneral[entry.key] == entry.value) {
          _pendingGeneral.remove(entry.key);
        }
      }
    } on Object catch (error) {
      // Kept pending; sent after the next successful load.
      debugPrint('Could not save pending settings: $error');
    }
  }

  Future<void> updateGeneralSetting(String key, String value) async {
    final String? previousValue = generalSettings[key];
    final int version = (_generalUpdateVersions[key] ?? 0) + 1;
    _generalUpdateVersions[key] = version;
    generalSettings = <String, String>{...generalSettings, key: value};
    if (repositoryProvider() == null) {
      // Engine away: keep the choice locally and save it once it is back.
      _pendingGeneral[key] = value;
      notifyListeners();
      return;
    }
    generalError = null;
    notifyListeners();
    try {
      await _client
          .putSettings(<EngineSetting>[
            EngineSetting(key: key, value: value, client: settingsClient),
          ])
          .timeout(requestTimeout);
      if (_pendingGeneral[key] == value) _pendingGeneral.remove(key);
    } on Object catch (error) {
      if (_generalUpdateVersions[key] != version) {
        return;
      }
      final Map<String, String> restoredSettings = <String, String>{
        ...generalSettings,
      }..remove(key);
      if (previousValue != null) {
        restoredSettings[key] = previousValue;
      }
      generalSettings = restoredSettings;
      generalError = error;
      notifyListeners();
    }
  }

  /// Reads the engine-wide tool retry limit. A missing or unreadable value
  /// keeps the default, which is also what the engine uses then.
  Future<void> _loadToolRetryLimit() async {
    try {
      final List<EngineSetting> rows = await _client
          .getSettings(key: toolRetryLimitKey)
          .timeout(requestTimeout);
      for (final EngineSetting row in rows) {
        if (row.client == null && row.tag == null) {
          final int? value = int.tryParse(row.value.trim());
          if (value != null) {
            toolRetryLimit = value.clamp(0, maxToolRetryLimit);
          }
        }
      }
    } on Object catch (error) {
      debugPrint('Could not load the tool retry limit: $error');
    }
  }

  /// Saves the tool retry limit engine-wide; the next turn uses it.
  Future<void> setToolRetryLimit(int value) async {
    final int next = value.clamp(0, maxToolRetryLimit);
    final int previous = toolRetryLimit;
    toolRetryLimit = next;
    toolRetryLimitError = null;
    notifyListeners();
    try {
      await _client
          .putSettings(<EngineSetting>[
            EngineSetting(key: toolRetryLimitKey, value: '$next'),
          ])
          .timeout(requestTimeout);
    } on Object catch (error) {
      toolRetryLimit = previous;
      toolRetryLimitError = error;
      notifyListeners();
    }
  }

  Future<void> loadModelConfigurations() async {
    if (isLoadingModels) return;
    isLoadingModels = true;
    modelsError = null;
    notifyListeners();
    try {
      modelConfigurations = await _client.listModelConfigurations().timeout(
        requestTimeout,
      );
    } on Object catch (error) {
      modelsError = error;
    } finally {
      isLoadingModels = false;
      notifyListeners();
    }
  }

  /// The providers a model can be set up with, or null until loaded. It is
  /// always the engine's own list; the catalogue only adds model counts.
  CatalogProviders? catalogProviders;
  bool isLoadingCatalog = false;

  /// Loads the provider list once; [force] reloads it (the Reload button).
  /// A failure leaves [catalogProviders] as it was, and the editor then falls
  /// back to typing the provider and model by hand.
  Future<void> loadCatalogProviders({bool force = false}) async {
    if (isLoadingCatalog || (catalogProviders != null && !force)) return;
    isLoadingCatalog = true;
    notifyListeners();
    try {
      catalogProviders = await _client.listCatalogProviders().timeout(
        requestTimeout,
      );
    } on Object catch (error) {
      // The editor works without the list; the model field stays free text.
      debugPrint("Couldn't load the model provider list: $error");
    } finally {
      isLoadingCatalog = false;
      notifyListeners();
    }
  }

  /// Models the catalogue lists for [provider], optionally filtered. Throws
  /// when the catalogue has no such provider or is unavailable.
  Future<CatalogModels> searchCatalogModels(
    CatalogProvider provider, {
    String? query,
    List<InputMode> inputModes = const <InputMode>[],
  }) => _client
      .listCatalogModels(provider.slug, query: query, inputModes: inputModes)
      .timeout(requestTimeout);

  /// Reads the models a custom endpoint serves. The key is used once by the
  /// engine; pass [modelConfigId] to reuse the key of a saved configuration.
  Future<CatalogModels> probeModelEndpoint({
    required ApiType apiType,
    String? baseUrl,
    String? apiKey,
    String? modelConfigId,
  }) => _client
      .probeModelEndpoint(
        apiType: apiType,
        baseUrl: baseUrl,
        apiKey: apiKey,
        modelConfigId: modelConfigId,
      )
      .timeout(const Duration(seconds: 12));

  Future<bool> saveModelConfiguration({
    ModelConfiguration? existing,
    required ModelConfigurationRequest request,
  }) async {
    modelsError = null;
    try {
      final ModelConfiguration saved = existing == null
          ? await _client
                .createModelConfiguration(request)
                .timeout(requestTimeout)
          : await _client
                .updateModelConfiguration(
                  id: existing.id,
                  configuration: request,
                )
                .timeout(requestTimeout);
      modelConfigurations = <ModelConfiguration>[
        for (final ModelConfiguration configuration in modelConfigurations)
          if (configuration.id == saved.id) saved else configuration,
        if (existing == null) saved,
      ];
      notifyListeners();
      return true;
    } on Object catch (error) {
      modelsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteModelConfiguration(
    ModelConfiguration configuration,
  ) async {
    modelsError = null;
    try {
      await _client
          .deleteModelConfiguration(configuration.id)
          .timeout(requestTimeout);
      modelConfigurations = modelConfigurations
          .where((ModelConfiguration item) => item.id != configuration.id)
          .toList(growable: false);
      notifyListeners();
      return true;
    } on Object catch (error) {
      modelsError = error;
      notifyListeners();
      return false;
    }
  }

  // --- connections ----------------------------------------------------------------------------

  Future<void> loadConnections() async {
    if (isLoadingConnections) return;
    isLoadingConnections = true;
    connectionsError = null;
    notifyListeners();
    try {
      connections = await _client.listConnections().timeout(requestTimeout);
      if (connectionProviders.isEmpty) {
        // The list of known services is a convenience: the page works without it.
        try {
          connectionProviders = await _client
              .listConnectionProviders()
              .timeout(requestTimeout);
        } on Object catch (error) {
          debugPrint('Could not load the known connection providers: $error');
        }
      }
    } on Object catch (error) {
      connectionsError = error;
    } finally {
      isLoadingConnections = false;
      notifyListeners();
    }
  }

  /// Re-reads the connections after the engine reported a stored credential or a finished
  /// sign-in; never skipped because a load is running, and a failure keeps the old list.
  Future<void> refreshConnections() async {
    try {
      connections = await _client.listConnections().timeout(requestTimeout);
    } on Object catch (error) {
      connectionsError = error;
    }
    if (!_disposed) notifyListeners();
  }

  /// Creates a connection; null when it failed ([connectionsError] holds the reason).
  Future<ConnectionEntry?> createConnection(ConnectionRequest request) async {
    connectionsError = null;
    try {
      final ConnectionEntry created = await _client
          .createConnection(request)
          .timeout(installTimeout);
      connections = <ConnectionEntry>[...connections, created];
      notifyListeners();
      return created;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return null;
    }
  }

  Future<bool> deleteConnection(ConnectionEntry connection) async {
    connectionsError = null;
    try {
      await _client.deleteConnection(connection.id).timeout(requestTimeout);
      connections = <ConnectionEntry>[
        for (final ConnectionEntry item in connections)
          if (item.id != connection.id) item,
      ];
      notifyListeners();
      return true;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> setConnectionEnabled(
    ConnectionEntry connection, {
    required bool enabled,
  }) async {
    connectionsError = null;
    try {
      final ConnectionEntry updated = await _client
          .setConnectionEnabled(connection.id, enabled: enabled)
          .timeout(requestTimeout);
      _replaceConnection(updated);
      return true;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return false;
    }
  }

  /// Stores the typed credential on the engine (encrypted; never returned).
  Future<bool> saveConnectionCredential(
    ConnectionEntry connection, {
    required String secret,
    String? username,
  }) async {
    connectionsError = null;
    try {
      final ConnectionEntry updated = await _client
          .setConnectionSecret(connection.id, secret: secret, username: username)
          .timeout(requestTimeout);
      _replaceConnection(updated);
      return true;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return false;
    }
  }

  /// Starts the browser sign-in of an OAuth connection and opens its page. The engine also shows
  /// the sign-in card (with the paste fallback) in the chat of every connected client.
  Future<bool> signInConnection(ConnectionEntry connection) async {
    connectionsError = null;
    try {
      final ToolAuthorizeResult result = await _client
          .signInConnection(connection.id)
          .timeout(requestTimeout);
      if (result.isConnected) {
        await refreshConnections();
        return true;
      }
      final Uri? uri = result.url == null ? null : Uri.tryParse(result.url!);
      if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
        await urlLauncher(uri);
      }
      return true;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> signOutConnection(ConnectionEntry connection) async {
    connectionsError = null;
    try {
      await _client.signOutConnection(connection.id).timeout(requestTimeout);
      await refreshConnections();
      return true;
    } on Object catch (error) {
      connectionsError = error;
      notifyListeners();
      return false;
    }
  }

  void _replaceConnection(ConnectionEntry updated) {
    connections = <ConnectionEntry>[
      for (final ConnectionEntry item in connections)
        if (item.id == updated.id) updated else item,
    ];
    notifyListeners();
  }

  Future<void> loadTools() async {
    if (isLoadingTools) return;
    isLoadingTools = true;
    toolsError = null;
    notifyListeners();
    try {
      tools = await _client.listTools().timeout(requestTimeout);
    } on Object catch (error) {
      toolsError = error;
    } finally {
      isLoadingTools = false;
      notifyListeners();
    }
  }

  Future<bool> saveTool({
    ToolRegistryEntry? existing,
    required ToolRegistryRequest request,
  }) async {
    toolsError = null;
    try {
      final ToolRegistryEntry saved = existing == null
          ? await _client.createTool(request).timeout(requestTimeout)
          : await _client
                .updateTool(uuid: existing.uuid, tool: request)
                .timeout(requestTimeout);
      tools = <ToolRegistryEntry>[
        for (final ToolRegistryEntry tool in tools)
          if (tool.uuid == saved.uuid) saved else tool,
        if (existing == null) saved,
      ];
      notifyListeners();
      return true;
    } on Object catch (error) {
      toolsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteTool(ToolRegistryEntry tool) async {
    toolsError = null;
    try {
      await _client.deleteTool(tool.uuid).timeout(requestTimeout);
      tools = tools
          .where((ToolRegistryEntry item) => item.uuid != tool.uuid)
          .toList(growable: false);
      notifyListeners();
      return true;
    } on Object catch (error) {
      toolsError = error;
      notifyListeners();
      return false;
    }
  }

  /// Connects to the tool's server and lists what it offers. Returns null when
  /// the request itself failed ([toolsError] is set then).
  Future<ToolTestResult?> testTool(ToolRegistryEntry tool) async {
    toolsError = null;
    testingToolUuids.add(tool.uuid);
    toolTestResults.remove(tool.uuid);
    notifyListeners();
    try {
      final ToolTestResult result = await _client
          .testTool(tool.uuid)
          .timeout(requestTimeout);
      toolTestResults[tool.uuid] = result;
      return result;
    } on Object catch (error) {
      toolsError = error;
      return null;
    } finally {
      testingToolUuids.remove(tool.uuid);
      notifyListeners();
    }
  }

  /// Starts an OAuth sign-in for [tool]. A `connected` result means a valid
  /// token already exists (the tool list is refreshed). Returns null when the
  /// request failed ([toolsError] is set then).
  Future<ToolAuthorizeResult?> authorizeTool(ToolRegistryEntry tool) async {
    toolsError = null;
    try {
      final ToolAuthorizeResult result = await _client
          .authorizeTool(tool.uuid)
          .timeout(requestTimeout);
      if (result.isConnected) await _reloadTools();
      return result;
    } on Object catch (error) {
      toolsError = error;
      notifyListeners();
      return null;
    }
  }

  /// Forgets the stored OAuth tokens of [tool].
  Future<bool> disconnectTool(ToolRegistryEntry tool) async {
    toolsError = null;
    try {
      await _client.disconnectToolOAuth(tool.uuid).timeout(requestTimeout);
      await _reloadTools();
      return true;
    } on Object catch (error) {
      toolsError = error;
      notifyListeners();
      return false;
    }
  }

  /// Finishes a sign-in with the pasted [redirectUrl] (or [code]/[state]) and
  /// refreshes the tools. On failure [toolsError] holds the engine's reason.
  Future<bool> completeOAuth(
    String authId, {
    String? redirectUrl,
    String? code,
    String? state,
  }) async {
    toolsError = null;
    try {
      await _client
          .completeOAuth(
            authId,
            redirectUrl: redirectUrl,
            code: code,
            state: state,
          )
          .timeout(requestTimeout);
      await _reloadTools();
      return true;
    } on Object catch (error) {
      toolsError = error;
      notifyListeners();
      return false;
    }
  }

  /// Re-reads the registry; unlike [loadTools] it is never skipped because a
  /// load is already running, and it keeps [toolsError] from a failed refresh.
  Future<void> _reloadTools() async {
    try {
      tools = await _client.listTools().timeout(requestTimeout);
    } on Object catch (error) {
      toolsError = error;
    }
    // Refreshes fire without being awaited, so the page may be gone by now.
    if (!_disposed) notifyListeners();
  }

  /// The on-device speech models, or null until loaded.
  LocalSpeechState? localSpeech;
  bool isLoadingLocalSpeech = false;
  Object? localSpeechError;
  Timer? _localSpeechPoll;

  /// How often download progress is read while a model is downloading.
  static const Duration localSpeechPollInterval = Duration(seconds: 1);

  Future<void> loadLocalSpeech({bool silent = false}) async {
    if (isLoadingLocalSpeech && !silent) return;
    _localSpeechPoll?.cancel();
    if (!silent) {
      isLoadingLocalSpeech = true;
      localSpeechError = null;
      notifyListeners();
    }
    try {
      final LocalSpeechState loaded = await _client.getLocalSpeech().timeout(
        requestTimeout,
      );
      if (_disposed) return;
      localSpeech = loaded;
      localSpeechError = null;
    } on Object catch (error) {
      if (_disposed) return;
      localSpeechError = error;
    } finally {
      if (!_disposed) {
        isLoadingLocalSpeech = false;
        notifyListeners();
        _scheduleLocalSpeechPoll();
      }
    }
  }

  void _scheduleLocalSpeechPoll() {
    _localSpeechPoll?.cancel();
    if (_disposed || localSpeech?.isBusy != true) return;
    _localSpeechPoll = Timer(
      localSpeechPollInterval,
      () => unawaited(loadLocalSpeech(silent: true)),
    );
  }

  /// Starts the engine downloading [modelId]; progress follows by polling.
  Future<void> downloadLocalSpeech(String modelId) => _changeLocalSpeech(
    (RestEngineClient client) => client.downloadLocalSpeech(modelId),
  );

  /// Chooses the dictation model (null for none). It does not download it.
  Future<void> selectLocalSpeech(String? modelId) => _changeLocalSpeech(
    (RestEngineClient client) => client.selectLocalSpeech(modelId),
  );

  /// Cancels a download or deletes a model's files.
  Future<void> removeLocalSpeech(String modelId) => _changeLocalSpeech(
    (RestEngineClient client) => client.removeLocalSpeech(modelId),
  );

  Future<void> _changeLocalSpeech(
    Future<LocalSpeechState> Function(RestEngineClient client) change,
  ) async {
    localSpeechError = null;
    try {
      final LocalSpeechState updated = await change(_client)
          .timeout(requestTimeout);
      if (_disposed) return;
      localSpeech = updated;
    } on Object catch (error) {
      if (_disposed) return;
      localSpeechError = error;
    }
    notifyListeners();
    _scheduleLocalSpeechPoll();
    // A model was chosen, downloaded or removed: the note taker may have
    // become usable (or not).
    unawaited(loadMeetingNotes());
  }

  /// The meeting note taker's switch, or null until loaded.
  MeetingNotesSettings? meetingNotes;
  bool isSavingMeetingNotes = false;

  /// Why the last load or change failed, in words for the user.
  String? meetingNotesError;

  Future<void> loadMeetingNotes() async {
    try {
      final MeetingNotesSettings loaded = await _client
          .getMeetingNotesSettings()
          .timeout(requestTimeout);
      if (_disposed) return;
      meetingNotes = loaded;
      meetingNotesError = null;
    } on Object catch (error) {
      if (_disposed) return;
      meetingNotesError = _meetingNotesProblem(error);
    }
    if (!_disposed) notifyListeners();
  }

  /// Turns the note taker on or off. The engine refuses "on" without a
  /// usable speech-to-text model and says why; that reason is shown.
  Future<void> setMeetingNotesEnabled(bool enabled) async {
    if (isSavingMeetingNotes) return;
    isSavingMeetingNotes = true;
    meetingNotesError = null;
    notifyListeners();
    try {
      meetingNotes = await _client
          .setMeetingNotesEnabled(enabled)
          .timeout(requestTimeout);
    } on Object catch (error) {
      if (_disposed) return;
      meetingNotesError = _meetingNotesProblem(error);
      // The engine sends the current state with a refusal; read it again.
      unawaited(loadMeetingNotes());
    } finally {
      if (!_disposed) {
        isSavingMeetingNotes = false;
        notifyListeners();
      }
    }
  }

  /// The system-wide dictation shortcut, or null until loaded.
  DictationShortcutSettings? dictationShortcut;
  bool isSavingDictationShortcut = false;
  String? dictationShortcutError;

  Future<void> loadDictationShortcut() async {
    try {
      final DictationShortcutSettings loaded = await _client
          .getDictationShortcut()
          .timeout(requestTimeout);
      if (_disposed) return;
      dictationShortcut = loaded;
      dictationShortcutError = null;
    } on Object catch (error) {
      if (_disposed) return;
      dictationShortcutError = _shortcutProblem(error);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> setDictationShortcutEnabled(bool enabled) async {
    if (isSavingDictationShortcut) return;
    isSavingDictationShortcut = true;
    dictationShortcutError = null;
    notifyListeners();
    try {
      dictationShortcut = await _client
          .setDictationShortcutEnabled(enabled)
          .timeout(requestTimeout);
    } on Object catch (error) {
      if (_disposed) return;
      dictationShortcutError = _shortcutProblem(error);
      unawaited(loadDictationShortcut());
    } finally {
      if (!_disposed) {
        isSavingDictationShortcut = false;
        notifyListeners();
      }
    }
  }

  static String _shortcutProblem(Object error) {
    if (error is EngineApiException) {
      final String? message = error.engineMessage;
      if (message != null && message.trim().isNotEmpty) return message;
      if (error.statusCode == 404 || error.statusCode == 501) {
        return 'This engine has no system-wide shortcut. Update the engine.';
      }
    }
    return 'The shortcut setting could not be loaded.';
  }

  static String _meetingNotesProblem(Object error) {
    if (error is EngineApiException) {
      final String? message = error.engineMessage;
      if (message != null && message.trim().isNotEmpty) return message;
      if (error.statusCode == 404 || error.statusCode == 501) {
        return 'This engine has no meeting note taker. Update the engine.';
      }
    }
    return 'The meeting note taker setting could not be loaded.';
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _localSpeechPoll?.cancel();
    super.dispose();
  }

  /// Refreshes [tools] after the engine reported a finished sign-in.
  Future<void> refreshTools() => _reloadTools();

  Future<void> loadSkills() async {
    if (isLoadingSkills) return;
    isLoadingSkills = true;
    skillsError = null;
    notifyListeners();
    try {
      skills = await _client.listSkills().timeout(requestTimeout);
    } on Object catch (error) {
      skillsError = error;
    } finally {
      isLoadingSkills = false;
      notifyListeners();
    }
  }

  Future<bool> saveSkill({
    SkillEntry? existing,
    required SkillRequest request,
  }) async {
    skillsError = null;
    try {
      final SkillEntry saved = existing == null
          ? await _client.createSkill(request).timeout(requestTimeout)
          : await _client
                .updateSkill(uuid: existing.uuid, skill: request)
                .timeout(requestTimeout);
      skills = <SkillEntry>[
        for (final SkillEntry skill in skills)
          if (skill.uuid == saved.uuid) saved else skill,
        if (existing == null) saved,
      ];
      notifyListeners();
      return true;
    } on Object catch (error) {
      skillsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteSkill(SkillEntry skill) async {
    skillsError = null;
    try {
      await _client.deleteSkill(skill.uuid).timeout(requestTimeout);
      skills = skills
          .where((SkillEntry item) => item.uuid != skill.uuid)
          .toList(growable: false);
      notifyListeners();
      return true;
    } on Object catch (error) {
      skillsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<void> loadPlugins() async {
    // Share one in-flight load so concurrent callers (connect + section
    // activation) all await the same real completion rather than a caller
    // getting an immediately-resolved future and acting on a stale list.
    final Future<void>? inFlight = _pluginsLoad;
    if (inFlight != null) return inFlight;
    final Future<void> load = _loadPluginsOnce();
    _pluginsLoad = load;
    try {
      await load;
    } finally {
      _pluginsLoad = null;
    }
  }

  Future<void> _loadPluginsOnce() async {
    isLoadingPlugins = true;
    pluginsError = null;
    notifyListeners();
    try {
      // Installing a zip/url can take a moment; allow more than the default.
      plugins = await _client.listPlugins().timeout(requestTimeout);
      hasLoadedPlugins = true;
    } on Object catch (error) {
      pluginsError = error;
    } finally {
      isLoadingPlugins = false;
      notifyListeners();
    }
  }

  Future<bool> savePlugin({
    PluginEntry? existing,
    required PluginRequest request,
  }) async {
    pluginsError = null;
    try {
      final PluginEntry saved = existing == null
          ? await _client.createPlugin(request).timeout(installTimeout)
          : await _client
                .updatePlugin(uuid: existing.uuid, plugin: request)
                .timeout(installTimeout);
      plugins = <PluginEntry>[
        for (final PluginEntry plugin in plugins)
          if (plugin.uuid == saved.uuid) saved else plugin,
        if (existing == null) saved,
      ];
      notifyListeners();
      return true;
    } on Object catch (error) {
      pluginsError = error;
      notifyListeners();
      return false;
    }
  }

  Future<bool> deletePlugin(PluginEntry plugin) async {
    pluginsError = null;
    try {
      await _client.deletePlugin(plugin.uuid).timeout(requestTimeout);
      plugins = plugins
          .where((PluginEntry item) => item.uuid != plugin.uuid)
          .toList(growable: false);
      notifyListeners();
      return true;
    } on Object catch (error) {
      pluginsError = error;
      notifyListeners();
      return false;
    }
  }

  String? get joiningToken => repositoryProvider()?.rest.token;

  RestEngineClient get _client {
    final RestEngineClient? client = repositoryProvider()?.rest;
    if (client == null) {
      throw StateError('The Subconscious engine is not connected.');
    }
    return client;
  }
}
