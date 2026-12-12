import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:http/http.dart' as http;
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// Which of a plugin's manifest views to render.
enum PluginViewSlot { context, main }

/// Keep-alive tokens so a plugin's web view survives being swapped out of the
/// widget tree (switching away from the Plugins section and back) instead of
/// being disposed and reloaded. Keyed by plugin + slot + version, so a
/// reinstalled/updated plugin still gets a fresh web view. This lives at
/// library scope because the panels that host the view are rebuilt on every
/// section switch; the token must outlive them.
final Map<String, InAppWebViewKeepAlive> _keepAlive =
    <String, InAppWebViewKeepAlive>{};

InAppWebViewKeepAlive _keepAliveFor(PluginEntry plugin, PluginViewSlot slot) {
  final String key =
      '${plugin.uuid}:${slot.name}:${plugin.updatedAt?.toIso8601String() ?? ''}';
  return _keepAlive.putIfAbsent(key, InAppWebViewKeepAlive.new);
}

/// Drops any kept-alive web views for a plugin (call when it is uninstalled or
/// disabled, so its native web view is not kept around).
void disposePluginViews(String pluginUuid) {
  _keepAlive.removeWhere(
    (String key, _) => key.startsWith('$pluginUuid:'),
  );
}

/// Renders one of a plugin's views (its `context` or `main` HTML entry point)
/// inside a hardened [InAppWebView]. The entry HTML and its same-origin
/// `<link>`/`<script>` resources are read from the engine in Dart (the
/// authenticated `GET /api/v1/plugins/{uuid}/file/{path}` route), inlined into a
/// single self-contained document, and handed to the web view as in-memory data
/// with an opaque `baseUrl` — the page then runs locally with no network of its
/// own, exactly like opening a file (the document preview uses the same
/// `initialData` approach). Popups, downloads, device permissions and any
/// non-opaque navigation are denied. A small `window.subconscious` bridge is
/// injected before the page runs; storage calls round-trip to the engine
/// through the same authenticated Dart client.
final class PluginView extends StatefulWidget {
  const PluginView({
    required this.plugin,
    required this.slot,
    required this.engineBaseUri,
    required this.engineToken,
    this.activeWorkspaceUuid,
    super.key,
  });

  final PluginEntry plugin;
  final PluginViewSlot slot;
  final Uri engineBaseUri;
  final String engineToken;

  /// The workspace a plugin's storage writes are scoped to; null writes global
  /// records (also used when the app has no active workspace).
  final String? activeWorkspaceUuid;

  @override
  State<PluginView> createState() => _PluginViewState();
}

final class _PluginViewState extends State<PluginView> {
  InAppWebViewController? _controller;
  final http.Client _http = http.Client();

  /// The prepared, self-contained HTML for the current plugin/slot/revision.
  Future<String>? _page;
  String _themeJson = '{}';
  int _revision = 0;

  /// An opaque origin for the page, so it is treated as a sandboxed site that
  /// cannot reach the app or engine except through the injected bridge.
  static const String _baseUrl = 'https://plugin.invalid/';

  bool get _storageAllowed => widget.plugin.capabilities['storage'] == true;

  String? get _entryPath => switch (widget.slot) {
    PluginViewSlot.context => widget.plugin.views['context'],
    PluginViewSlot.main => widget.plugin.views['main'],
  };

  /// The engine file-route URL for a package-relative path.
  Uri _engineFileUri(String relative) {
    final String encoded = relative
        .split('/')
        .where((String segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    final String base = widget.engineBaseUri.toString().endsWith('/')
        ? widget.engineBaseUri.toString()
        : '${widget.engineBaseUri}/';
    return Uri.parse(base).resolve(
      'plugins/${Uri.encodeComponent(widget.plugin.uuid)}/file/$encoded',
    );
  }

  /// Reads a package file from the engine as text (authenticated). Returns null
  /// on any error so inlining can skip a missing/failed resource.
  Future<String?> _readFile(String relative) async {
    try {
      final http.Response res = await _http.get(
        _engineFileUri(relative),
        headers: _authHeaders,
      );
      return res.statusCode == 200 ? res.body : null;
    } on Object catch (error) {
      debugPrint('[PluginView] could not read $relative: $error');
      return null;
    }
  }

  /// Resolves a package-relative href against the entry file's directory.
  String _resolveRelative(String entry, String href) {
    final int slash = entry.lastIndexOf('/');
    final String dir = slash >= 0 ? entry.substring(0, slash + 1) : '';
    final List<String> parts = <String>[];
    for (final String segment in '$dir$href'.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(segment);
      }
    }
    return parts.join('/');
  }

  static bool _isLocalRef(String url) {
    final String u = url.trim();
    if (u.isEmpty) return false;
    final String lower = u.toLowerCase();
    // Leave remote, data, protocol-relative and anchor refs untouched.
    return !(lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('//') ||
        lower.startsWith('data:') ||
        lower.startsWith('#') ||
        lower.startsWith('mailto:'));
  }

  /// Builds a single self-contained HTML document: the entry file with its
  /// same-origin stylesheets and scripts inlined, so the page needs no network.
  Future<String> _preparePage() async {
    final String? entry = _entryPath;
    if (entry == null || entry.isEmpty) {
      throw StateError('This plugin has no ${widget.slot.name} view.');
    }
    final String? html = await _readFile(entry);
    if (html == null) {
      throw StateError('The plugin view could not be read.');
    }
    String out = html;

    // Inline <link rel="stylesheet" href="local.css"> -> <style>…</style>.
    out = await _replaceAllAsync(
      out,
      RegExp(
        r'''<link\b[^>]*\brel\s*=\s*['"]?stylesheet['"]?[^>]*>''',
        caseSensitive: false,
      ),
      (Match m) async {
        final String tag = m.group(0)!;
        final String? href = _attr(tag, 'href');
        if (href == null || !_isLocalRef(href)) return tag;
        final String? css = await _readFile(_resolveRelative(entry, href));
        if (css == null) return tag;
        return '<style>\n$css\n</style>';
      },
    );

    // Inline <script src="local.js"> -> <script>…</script> (keep attributes off
    // so the inlined code runs inline; defer/async no longer apply).
    out = await _replaceAllAsync(
      out,
      RegExp(
        r'''<script\b[^>]*\bsrc\s*=\s*['"][^'"]+['"][^>]*>\s*</script>''',
        caseSensitive: false,
      ),
      (Match m) async {
        final String tag = m.group(0)!;
        final String? src = _attr(tag, 'src');
        if (src == null || !_isLocalRef(src)) return tag;
        final String? js = await _readFile(_resolveRelative(entry, src));
        if (js == null) return tag;
        // Guard against an accidental </script> in the source closing the tag.
        final String safe = js.replaceAll('</script>', '<\\/script>');
        return '<script>\n$safe\n</script>';
      },
    );
    return out;
  }

  /// A value of an HTML attribute from a tag string (single/double quoted).
  static String? _attr(String tag, String name) {
    final RegExpMatch? m = RegExp(
      '''\\b$name\\s*=\\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    ).firstMatch(tag);
    return m == null ? null : (m.group(1) ?? m.group(2));
  }

  /// Like [String.replaceAllMapped] but the replacement is async.
  static Future<String> _replaceAllAsync(
    String input,
    RegExp pattern,
    Future<String> Function(Match) replace,
  ) async {
    final StringBuffer buffer = StringBuffer();
    int last = 0;
    for (final Match m in pattern.allMatches(input)) {
      buffer.write(input.substring(last, m.start));
      buffer.write(await replace(m));
      last = m.end;
    }
    buffer.write(input.substring(last));
    return buffer.toString();
  }

  static String _cssColor(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final String next = jsonEncode(<String, String>{
      'background': _cssColor(colors.surface),
      'foreground': _cssColor(colors.onSurface),
      'accent': _cssColor(colors.primary),
      // Kit surfaces/borders so an "official" plugin can match the app chrome.
      'surface': _cssColor(colors.surface),
      'field': _cssColor(colors.surfaceContainerLowest),
      'border': _cssColor(colors.outlineVariant),
      'muted': _cssColor(colors.onSurfaceVariant),
      'onAccent': _cssColor(colors.onPrimary),
      'selected': _cssColor(colors.secondaryContainer),
      'onSelected': _cssColor(colors.onSecondaryContainer),
      'brightness': theme.brightness == Brightness.dark ? 'dark' : 'light',
    });
    if (next == _themeJson) return;
    _themeJson = next;
    unawaited(_pushTheme());
  }

  @override
  void initState() {
    super.initState();
    _maybePreparePage();
  }

  /// Starts loading the page only when there is a valid view to show, so an
  /// invalid plugin or a missing slot never triggers a network read.
  void _maybePreparePage() {
    final String? entry = _entryPath;
    _page = (!widget.plugin.valid || entry == null || entry.isEmpty)
        ? null
        : _preparePage();
  }

  @override
  void didUpdateWidget(covariant PluginView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A different plugin/view/slot/version means a fresh page.
    if (oldWidget.plugin.uuid != widget.plugin.uuid ||
        oldWidget.slot != widget.slot ||
        oldWidget.plugin.updatedAt != widget.plugin.updatedAt) {
      setState(() {
        _revision++;
        _maybePreparePage();
      });
    }
  }

  @override
  void dispose() {
    _controller = null;
    _http.close();
    super.dispose();
  }

  /// The bootstrap injected before the page runs. It exposes a frozen, async
  /// `window.subconscious` whose methods round-trip JSON to Dart through the
  /// `subconsciousHarness` handler, and a theme callback the host can call.
  String get _bootstrap => '''
(function () {
  if (window.subconscious) return;
  var theme = $_themeJson;
  var themeListeners = [];
  function post(payload) {
    return window.flutter_inappwebview.callHandler('subconsciousHarness', JSON.stringify(payload));
  }
  window.__subconsciousApplyTheme = function (next) {
    theme = next;
    themeListeners.slice().forEach(function (cb) { try { cb(next); } catch (e) {} });
  };
  var api = {
    version: 1,
    pluginId: ${jsonEncode(widget.plugin.pluginId)},
    view: ${jsonEncode(widget.slot.name)},
    theme: function () { return theme; },
    onThemeChange: function (cb) { if (typeof cb === 'function') themeListeners.push(cb); },
    workspace: function () { return post({ method: 'workspace' }); },
    notify: function (level, message) {
      return post({ method: 'notify', level: String(level || 'info'), message: String(message || '') });
    },
    ready: function () { return post({ method: 'ready' }); }
  };
  ${_storageAllowed ? _storageBootstrap : ''}
  window.subconscious = Object.freeze(api);
})();
''';

  /// Added to `window.subconscious` only when the manifest grants `storage`.
  /// Each call round-trips to the engine; `{ global: true }` targets the shared
  /// (cross-workspace) record instead of the active workspace's.
  static const String _storageBootstrap = '''
  api.storage = Object.freeze({
    get: function (key, opts) {
      return post({ method: 'storage.get', key: String(key || ''), global: !!(opts && opts.global) });
    },
    set: function (key, value, opts) {
      return post({ method: 'storage.set', key: String(key || ''), value: String(value == null ? '' : value), global: !!(opts && opts.global) });
    },
    remove: function (key, opts) {
      return post({ method: 'storage.remove', key: String(key || ''), global: !!(opts && opts.global) });
    },
    keys: function (opts) {
      return post({ method: 'storage.keys', all: !!(opts && opts.all), global: !!(opts && opts.global) });
    }
  });''';

  Future<void> _pushTheme() async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    try {
      await controller.evaluateJavascript(
        source:
            'window.__subconsciousApplyTheme && '
            'window.__subconsciousApplyTheme($_themeJson);',
      );
    } on Object catch (error) {
      // Theme sync is cosmetic; never let it break rendering.
      debugPrint('[PluginView] theme sync failed: $error');
    }
  }

  /// Answers a `window.subconscious` call. Returns a JSON-encodable value.
  Future<Object?> _onHarnessCall(List<dynamic> args) async {
    if (args.isEmpty) return null;
    final Map<String, dynamic>? call = _decode(args.first);
    if (call == null) return null;
    switch (call['method']) {
      case 'workspace':
        return <String, Object?>{'uuid': widget.activeWorkspaceUuid};
      case 'notify':
        debugPrint(
          '[PluginView] ${widget.plugin.pluginId} '
          '${call['level']}: ${call['message']}',
        );
        return <String, Object?>{'ok': true};
      case 'ready':
        return <String, Object?>{'ok': true};
      case 'storage.get':
        return _storageGet(call, keysOnly: false);
      case 'storage.keys':
        return _storageKeys(call);
      case 'storage.set':
        return _storageSet(call);
      case 'storage.remove':
        return _storageRemove(call);
      default:
        return <String, Object?>{'ok': false, 'error': 'Unknown method.'};
    }
  }

  /// The `plugins/{uuid}/data[suffix]` endpoint for this plugin, with the scope
  /// and any extra query parameters. A call is global when the plugin asked for
  /// it, or when there is no active workspace.
  Uri _dataUri({
    required bool global,
    String suffix = '',
    Map<String, String> query = const <String, String>{},
  }) {
    final String base = widget.engineBaseUri.toString().endsWith('/')
        ? widget.engineBaseUri.toString()
        : '${widget.engineBaseUri}/';
    final String workspace = global
        ? 'global'
        : (widget.activeWorkspaceUuid ?? 'global');
    return Uri.parse(base)
        .resolve('plugins/${Uri.encodeComponent(widget.plugin.uuid)}/data$suffix')
        .replace(queryParameters: <String, String>{'workspace': workspace, ...query});
  }

  Map<String, String> get _authHeaders => <String, String>{
    if (widget.engineToken.isNotEmpty)
      'Authorization': 'Bearer ${widget.engineToken}',
  };

  Future<Object?> _storageGet(
    Map<String, dynamic> call, {
    required bool keysOnly,
  }) async {
    if (!_storageAllowed) return _denied();
    final Uri uri = _dataUri(
      global: call['global'] == true,
      query: <String, String>{'key': (call['key'] ?? '').toString()},
    );
    try {
      final http.Response res = await _http.get(uri, headers: _authHeaders);
      if (res.statusCode != 200) return _httpError(res);
      final Map<String, dynamic> body =
          jsonDecode(res.body) as Map<String, dynamic>;
      return <String, Object?>{'ok': true, 'value': body['value']};
    } on Object catch (error) {
      return <String, Object?>{'ok': false, 'error': '$error'};
    }
  }

  Future<Object?> _storageKeys(Map<String, dynamic> call) async {
    if (!_storageAllowed) return _denied();
    final Uri uri = _dataUri(
      global: call['global'] == true,
      suffix: '/keys',
      query: <String, String>{if (call['all'] == true) 'all': 'true'},
    );
    try {
      final http.Response res = await _http.get(uri, headers: _authHeaders);
      if (res.statusCode != 200) return _httpError(res);
      final Map<String, dynamic> body =
          jsonDecode(res.body) as Map<String, dynamic>;
      return <String, Object?>{'ok': true, 'keys': body['keys']};
    } on Object catch (error) {
      return <String, Object?>{'ok': false, 'error': '$error'};
    }
  }

  Future<Object?> _storageSet(Map<String, dynamic> call) async {
    if (!_storageAllowed) return _denied();
    final Uri uri = _dataUri(
      global: call['global'] == true,
      query: <String, String>{'key': (call['key'] ?? '').toString()},
    );
    try {
      final http.Response res = await _http.put(
        uri,
        headers: <String, String>{
          ..._authHeaders,
          'Content-Type': 'application/json',
        },
        body: jsonEncode(<String, Object?>{'value': (call['value'] ?? '').toString()}),
      );
      return res.statusCode == 204
          ? <String, Object?>{'ok': true}
          : _httpError(res);
    } on Object catch (error) {
      return <String, Object?>{'ok': false, 'error': '$error'};
    }
  }

  Future<Object?> _storageRemove(Map<String, dynamic> call) async {
    if (!_storageAllowed) return _denied();
    final Uri uri = _dataUri(
      global: call['global'] == true,
      query: <String, String>{'key': (call['key'] ?? '').toString()},
    );
    try {
      final http.Response res = await _http.delete(uri, headers: _authHeaders);
      return <String, Object?>{'ok': res.statusCode == 204};
    } on Object catch (error) {
      return <String, Object?>{'ok': false, 'error': '$error'};
    }
  }

  Map<String, Object?> _denied() =>
      <String, Object?>{'ok': false, 'error': 'This plugin cannot use storage.'};

  Map<String, Object?> _httpError(http.Response res) {
    String message = 'Request failed (${res.statusCode}).';
    try {
      final Object? body = jsonDecode(res.body);
      if (body is Map && body['error'] is String) message = body['error'] as String;
    } on FormatException {
      // Keep the status-code message.
    }
    return <String, Object?>{'ok': false, 'error': message};
  }

  Map<String, dynamic>? _decode(Object? value) {
    Object? decoded = value;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } on FormatException {
        return null;
      }
    }
    if (decoded is! Map) return null;
    return decoded.map<String, dynamic>(
      (Object? k, Object? v) => MapEntry<String, dynamic>(k.toString(), v),
    );
  }

  void _onCreated(InAppWebViewController controller) {
    _controller = controller;
    controller.addJavaScriptHandler(
      handlerName: 'subconsciousHarness',
      callback: (List<dynamic> args) => _onHarnessCall(args),
    );
  }

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.plugin.valid) {
      return _message(
        widget.plugin.error?.trim().isNotEmpty ?? false
            ? context.tr(
                'plugins.view.unavailableWithReason',
                'This plugin is unavailable: {reason}',
                args: <String, Object?>{'reason': widget.plugin.error!.trim()},
              )
            : context.tr(
                'plugins.view.unavailable',
                'This plugin is unavailable.',
              ),
      );
    }
    final String? entry = _entryPath;
    if (entry == null || entry.isEmpty) {
      return _message(
        context.tr(
          'plugins.view.noView',
          'This plugin has no {slot} view.',
          args: <String, Object?>{'slot': widget.slot.name},
        ),
      );
    }
    return FutureBuilder<String>(
      future: _page,
      builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
        if (snapshot.hasError) {
          return _message(
            context.tr(
              'plugins.view.displayFailed',
              'The plugin could not be displayed.',
            ),
          );
        }
        final String? html = snapshot.data;
        if (html == null) {
          return const Center(child: CircularProgressIndicator(strokeWidth: 2));
        }
        return InAppWebView(
          key: ValueKey<String>(
            '${widget.plugin.uuid}:${widget.slot}:$_revision',
          ),
          // Keep the native web view alive across section switches so returning
          // to the plugin does not reload it.
          keepAlive: _keepAliveFor(widget.plugin, widget.slot),
          initialData: InAppWebViewInitialData(
            data: html,
            baseUrl: WebUri(_baseUrl),
          ),
          initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
            UserScript(
              source: _bootstrap,
              injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
            ),
          ]),
          initialSettings: InAppWebViewSettings(
            javaScriptEnabled: true,
            supportMultipleWindows: false,
            javaScriptCanOpenWindowsAutomatically: false,
            allowFileAccessFromFileURLs: false,
            allowUniversalAccessFromFileURLs: false,
            mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
            mediaPlaybackRequiresUserGesture: true,
            disableContextMenu: true,
            useShouldOverrideUrlLoading: true,
          ),
          onWebViewCreated: _onCreated,
          onLoadStop: (InAppWebViewController _, WebUri? url) => _pushTheme(),
          shouldOverrideUrlLoading:
              (
                InAppWebViewController _,
                NavigationAction action,
              ) async {
                // The page is self-contained (assets inlined); allow only the
                // initial in-memory document, block every other navigation.
                final WebUri? url = action.request.url;
                if (url == null || url.toString().startsWith(_baseUrl)) {
                  return NavigationActionPolicy.ALLOW;
                }
                return NavigationActionPolicy.CANCEL;
              },
          onCreateWindow:
              (InAppWebViewController _, CreateWindowAction action) async =>
                  false,
          onDownloadStartRequest:
              (InAppWebViewController _, DownloadStartRequest request) async {},
          onPermissionRequest:
              (InAppWebViewController _, PermissionRequest request) async =>
                  PermissionResponse(
                    resources: request.resources,
                    action: PermissionResponseAction.DENY,
                  ),
          onReceivedServerTrustAuthRequest:
              (
                InAppWebViewController _,
                URLAuthenticationChallenge challenge,
              ) async => ServerTrustAuthResponse(
                action: ServerTrustAuthResponseAction.CANCEL,
              ),
        );
      },
    );
  }
}
