import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

/// Which of a plugin's manifest views to render.
enum PluginViewSlot { context, main }

/// No-op on platforms without the web view (nothing is kept alive).
void disposePluginViews(String pluginUuid) {}

/// Web/unsupported-platform fallback. The sandboxed plugin web view is only
/// available where `dart:io` exists (native desktop and mobile); the web and
/// browser-extension renderer lands in a later step.
final class PluginView extends StatelessWidget {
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
  final String? activeWorkspaceUuid;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        context.tr(
          'plugins.view.unsupported',
          'Plugins are not available on this platform yet.',
        ),
        textAlign: TextAlign.center,
      ),
    ),
  );
}
