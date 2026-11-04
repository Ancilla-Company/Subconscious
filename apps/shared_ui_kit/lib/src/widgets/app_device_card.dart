import 'package:flutter/material.dart';

import 'app_card.dart';
import '../forms/app_form_widgets.dart';

/// One device, or one client of a device, in the account's device list: the
/// [title] (its name), a [subtitle] line (online state, kind, platform), an
/// optional [detail] line under it, a [badge] at the end of the title row, and
/// [actions] (Approve, Connect, Remove) in a button row below.
///
/// A [nested] tile is a client inside its device's card: indented and tighter.
/// Put tiles in an [AppDeviceCard]; it nests the clients for you. The device
/// (top) row is rendered by [AppDeviceCard] through [AppSectionCard], so only
/// the client rows use this tile directly now.
final class AppDeviceTile extends StatelessWidget {
  const AppDeviceTile({
    required this.title,
    required this.subtitle,
    this.detail,
    this.badge,
    this.actions = const <Widget>[],
    this.nested = false,
    super.key,
  });

  final String title;
  final String subtitle;
  final String? detail;

  /// A small status pill, such as an `AppBadge`.
  final Widget? badge;

  /// Plain `FilledButton`, `OutlinedButton` and `TextButton` children.
  final List<Widget> actions;
  final bool nested;

  /// This tile as a client row inside a device card.
  AppDeviceTile asClient() => AppDeviceTile(
    key: key,
    title: title,
    subtitle: subtitle,
    detail: detail,
    badge: badge,
    actions: actions,
    nested: true,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle? muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: nested
          ? const EdgeInsetsDirectional.only(
              start: 36,
              end: 16,
              top: 8,
              bottom: 8,
            )
          : const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 2),
                    Text(subtitle, style: muted),
                    if (detail != null) Text(detail!, style: muted),
                  ],
                ),
              ),
              if (badge != null) ...<Widget>[const SizedBox(width: 8), badge!],
            ],
          ),
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            AppButtonRow(children: actions),
          ],
        ],
      ),
    );
  }
}

/// The card of a device in the account's device list: the [device] on top, and
/// — when it has [clients] — an expander whose body holds the indented client
/// rows. Expansion is the kit's [AppSectionCard] (the same expander used by the
/// models/tools panels), so the header-is-one-button, chevron and open/close
/// animation are shared, not reimplemented. There is no divider between the
/// device and its clients. A device with no clients is a plain card.
final class AppDeviceCard extends StatelessWidget {
  const AppDeviceCard({
    required this.device,
    this.clients = const <AppDeviceTile>[],
    this.initiallyExpanded = true,
    this.titleStyle,
    super.key,
  });

  final AppDeviceTile device;
  final List<AppDeviceTile> clients;

  /// The device name's look when the card expands. Null uses the body text
  /// style, like the client rows, rather than the bold section heading.
  final TextStyle? titleStyle;

  /// Whether the clients start shown. Defaults to open so the list reads the
  /// same as before at a glance.
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    // No clients: a plain card with just the device tile (no expander chrome).
    if (clients.isEmpty) {
      return AppCard(padding: EdgeInsets.zero, child: device);
    }
    // One subtitle string for the section header: the device's status line and
    // its optional detail line, joined so both still read.
    final String subtitle = <String>[
      device.subtitle,
      if (device.detail != null && device.detail!.isNotEmpty) device.detail!,
    ].join('\n');
    return AppSectionCard(
      // Keyless by design: the parent list keys the AppDeviceCard so this inner
      // section keeps its expanded state across rebuilds.
      expandable: true,
      initiallyExpanded: initiallyExpanded,
      padding: const EdgeInsets.all(16),
      title: device.title,
      titleStyle: titleStyle ?? Theme.of(context).textTheme.bodyMedium,
      subtitle: subtitle.isEmpty ? null : subtitle,
      trailing: device.badge,
      // The device's own actions stay visible and interactive in the header,
      // outside the collapsing body.
      headerActions: device.actions.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 8),
              child: AppButtonRow(children: device.actions),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final AppDeviceTile client in clients) client.asClient(),
        ],
      ),
    );
  }
}
