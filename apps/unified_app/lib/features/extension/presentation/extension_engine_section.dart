import 'package:flutter/material.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

import '../extension_pairing_controller.dart';

/// "Engine" section of the Account page in the browser extension: pairs this
/// browser with a local engine, or tells the user remote engines connect by
/// themselves. Built from the shared form kit only.
final class ExtensionEngineSection extends StatefulWidget {
  const ExtensionEngineSection({required this.controller, super.key});

  final ExtensionPairingController controller;

  @override
  State<ExtensionEngineSection> createState() => _ExtensionEngineSectionState();
}

final class _ExtensionEngineSectionState extends State<ExtensionEngineSection> {
  final TextEditingController _url = TextEditingController(
    text: 'http://127.0.0.1:51516',
  );
  final TextEditingController _token = TextEditingController();
  bool _advanced = false;

  @override
  void initState() {
    super.initState();
    if (widget.controller.status == ExtensionEngineStatus.idle) {
      widget.controller.refresh();
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (BuildContext context, Widget? child) {
      final ExtensionPairingController controller = widget.controller;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AppSectionHeading(
            title: context.tr('extension.engine.heading', 'Engine'),
            topSpace: 0,
          ),
          const SizedBox(height: 8),
          AppCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ..._status(context, controller),
                if (controller.error != null) ...<Widget>[
                  const SizedBox(height: 12),
                  AppFormError(error: controller.error!),
                ],
              ],
            ),
          ),
          if (controller.status == ExtensionEngineStatus.notFound ||
              controller.status == ExtensionEngineStatus.found) ...<Widget>[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => setState(() => _advanced = !_advanced),
              child: Text(
                _advanced
                    ? context.tr(
                        'extension.engine.hideAdvanced',
                        'Hide: paste joining token',
                      )
                    : context.tr(
                        'extension.engine.showAdvanced',
                        'Advanced: paste joining token',
                      ),
              ),
            ),
            if (_advanced) _advancedForm(context, controller),
          ],
        ],
      );
    },
  );

  List<Widget> _status(
    BuildContext context,
    ExtensionPairingController controller,
  ) {
    switch (controller.status) {
      case ExtensionEngineStatus.idle:
      case ExtensionEngineStatus.searching:
        return <Widget>[
          Text(
            context.tr(
              'extension.engine.searching',
              'Looking for an engine on this computer...',
            ),
          ),
        ];
      case ExtensionEngineStatus.pairing:
        return <Widget>[
          Text(context.tr('extension.engine.pairing', 'Pairing this browser...')),
        ];
      case ExtensionEngineStatus.found:
        return <Widget>[
          Text(
            context.tr(
              'extension.engine.found',
              'Engine found at {authority}. Pair this browser to use its '
                  'tools and your workspaces.',
              args: <String, Object?>{
                'authority': controller.engine?.url.authority,
              },
            ),
          ),
          const SizedBox(height: 12),
          AppButtonRow(
            children: <Widget>[
              FilledButton(
                onPressed: controller.pair,
                child: Text(
                  context.tr('extension.engine.pair', 'Pair this browser'),
                ),
              ),
            ],
          ),
        ];
      case ExtensionEngineStatus.paired:
        return <Widget>[
          Text(
            context.tr(
              'extension.engine.pairedWith',
              'Paired with {engine}.',
              args: <String, Object?>{
                'engine':
                    controller.connection?.engineUrl ??
                    context.tr('extension.engine.theEngine', 'the engine'),
              },
            ),
          ),
          const SizedBox(height: 12),
          AppButtonRow(
            children: <Widget>[
              OutlinedButton(
                onPressed: controller.unpair,
                child: Text(context.tr('extension.engine.unpair', 'Unpair')),
              ),
            ],
          ),
        ];
      case ExtensionEngineStatus.notFound:
        return <Widget>[
          Text(
            context.tr(
              'extension.engine.notFound',
              'No engine found on this computer. Remote engines connect '
                  'automatically through your account.',
            ),
          ),
          const SizedBox(height: 12),
          AppButtonRow(
            children: <Widget>[
              OutlinedButton(
                onPressed: controller.refresh,
                child: Text(
                  context.tr('extension.engine.searchAgain', 'Search again'),
                ),
              ),
            ],
          ),
        ];
    }
  }

  Widget _advancedForm(
    BuildContext context,
    ExtensionPairingController controller,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      AppTextField(
        label: context.tr('extension.engine.address', 'Engine address'),
        controller: _url,
        keyboardType: TextInputType.url,
        autocorrect: false,
      ),
      const SizedBox(height: 12),
      AppTextField(
        label: context.tr('extension.engine.token', 'Joining token'),
        controller: _token,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
      ),
      const SizedBox(height: 12),
      AppButtonRow(
        children: <Widget>[
          FilledButton(
            onPressed: () =>
                controller.connectWithToken(url: _url.text, token: _token.text),
            child: Text(context.tr('extension.engine.connect', 'Connect')),
          ),
        ],
      ),
    ],
  );
}
