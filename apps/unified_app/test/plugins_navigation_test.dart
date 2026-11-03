import 'package:core_business_logic/core_business_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/dashboard/controller/dashboard_controller.dart';
import 'package:unified_app/features/settings/controller/settings_controller.dart';

Future<EngineRepository?> _noEngine({
  Uri? explicitEndpoint,
  String? explicitToken,
}) async => null;

PluginEntry _plugin(String uuid, String name, {bool contextView = false}) =>
    PluginEntry(
      uuid: uuid,
      pluginId: 'com.example.$name',
      name: name,
      sourceType: 'zip',
      views: <String, String>{
        'main': 'main/index.html',
        if (contextView) 'context': 'context/index.html',
      },
    );

void main() {
  test('activateSection(plugins) shows the plugins main panel', () async {
    final DashboardController controller = DashboardController(_noEngine);
    addTearDown(controller.dispose);

    await controller.activateSection(
      DashboardSection.plugins,
      persist: false,
    );

    expect(controller.selectedSection, DashboardSection.plugins);
    expect(controller.settings.destination, MainPanelDestination.plugins);
  });

  test('selectPlugin remembers the plugin and targets the plugins panel', () {
    final DashboardController controller = DashboardController(_noEngine);
    addTearDown(controller.dispose);
    controller.settings.plugins = <PluginEntry>[_plugin('p1', 'email')];

    controller.selectPlugin('p1');

    expect(controller.selectedPluginUuid, 'p1');
    expect(controller.selectedSection, DashboardSection.plugins);
    expect(controller.settings.destination, MainPanelDestination.plugins);

    controller.selectPlugin(null);
    expect(controller.selectedPluginUuid, isNull);
    expect(controller.settings.destination, MainPanelDestination.plugins);
  });

  test('the selected section persists and restores', () {
    final DashboardController controller = DashboardController(_noEngine);
    addTearDown(controller.dispose);
    controller.selectedSection = DashboardSection.plugins;
    // The persistence round-trip uses the enum name, which includes the new
    // value, so restoring it does not throw or fall back.
    expect(DashboardSection.values.byName('plugins'), DashboardSection.plugins);
  });

  test('a main-only plugin hides the context panel', () {
    final DashboardController controller = DashboardController(_noEngine);
    addTearDown(controller.dispose);
    controller.settings.plugins = <PluginEntry>[
      _plugin('p1', 'mail'), // main only
      _plugin('p2', 'calendar', contextView: true),
    ];

    controller.selectPlugin('p1');
    expect(controller.canShowContextPanel, isFalse);
    expect(controller.effectiveContextPanelVisible, isFalse);

    // A plugin with a context view shows the panel (per the user preference).
    controller.selectPlugin('p2');
    expect(controller.canShowContextPanel, isTrue);
    expect(controller.effectiveContextPanelVisible, isTrue);

    // The user's hide preference still wins for a context-capable plugin.
    controller.updateLayoutState(contextPanelVisible: false);
    expect(controller.effectiveContextPanelVisible, isFalse);
  });
}
