// Notification routing settings panel.
//
// Embedded inside the Notifications page (`notification_settings.dart`).
// Exposes:
//   * Master "Routing enabled" switch
//   * One row per NotificationCategory showing the current transports +
//     an "Edit" pencil that opens the per-category editor dialog.
//   * Test-send buttons for every transport (email, webhook, Pushover,
//     Telegram, Discord, MQTT) with inline success / error display.
//   * Per-transport credential entry forms.
//
// Style mirrors the existing settings widgets (SkotiqColors,
// SettingsSection, SettingRow). We never write to a transport's secret
// fields without the user clicking Save so the obscure text field is a
// no-op for the unchanged case.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/settings.dart' show NotificationsRows, PortRange;

import 'admin_only.dart';
import 'settings_widgets.dart';
import '../../../utils/snackbar_helper.dart';
import '../settings_authority.dart';

part 'notification_routing_settings/category_editor_dialog.dart';
part 'notification_routing_settings/transport_controls.dart';
part 'notification_routing_settings/email_transport_section.dart';
part 'notification_routing_settings/webhook_transport_section.dart';
part 'notification_routing_settings/pushover_transport_section.dart';
part 'notification_routing_settings/telegram_transport_section.dart';
part 'notification_routing_settings/discord_transport_section.dart';
part 'notification_routing_settings/mqtt_transport_section.dart';
part 'notification_routing_settings/home_assistant_section.dart';

class NotificationRoutingSettings extends ConsumerWidget {
  const NotificationRoutingSettings({
    super.key,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = SkotiqColors.of(context);

    if (ref.watch(settingsAuthorityProvider).isClient) {
      final where = ref.watch(hostSettingsStoreProvider) == null
          // Not linked: there is no host to ask yet.
          ? SettingRow(
              title: NotificationsRows.setUpImagingComputer.title,
              subtitle: NotificationsRows.setUpImagingComputer.subtitle,
              trailing: const SizedBox.shrink(),
              // What a linked imaging computer's alerts show here.
              standsInFor: [
                NotificationsRows.emailWebhookTelegramDiscord,
                ..._hostHomeAssistantRows,
                ..._hostBrokerRows,
                ..._localRoutingRows,
              ],
            )
          : switch (ref.watch(hostAdminAccessProvider)) {
              // The transports hold the host's credentials.
              AsyncValue(valueOrNull: false) => SettingRow(
                  title: NotificationsRows.emailWebhookTelegramDiscord.title,
                  subtitle:
                      NotificationsRows.emailWebhookTelegramDiscord.subtitle,
                  trailing: const AdminOnlyNotice(),
                  stackWhenNarrow: true,
                  standsInFor: [
                    NotificationsRows.setUpImagingComputer,
                    ..._localRoutingRows,
                  ],
                ),
              AsyncValue(valueOrNull: true) => null,
              AsyncValue(hasError: true) => SettingRow(
                  title: NotificationsRows.couldNotReadImaging.title,
                  subtitle: NotificationsRows.couldNotReadImaging.subtitle,
                  trailing: const SizedBox.shrink(),
                ),
              // The host has not said yet whether this link may read them.
              _ => SettingRow(
                  title: NotificationsRows.readingImagingComputer.title,
                  trailing: const SizedBox.shrink(),
                ),
            };
      if (where != null) {
        return Column(
          children: [
            SettingsSection(
                title: NotificationsRows.whereAlertsGo.title,
                children: [where]),
            // The host serves Home Assistant and its MQTT broker over its own
            // route, so a controller edits them here.
            const _HomeAssistantSection(),
          ],
        );
      }
    }
    final matrixAsync = ref.watch(notificationRoutingMatrixProvider);
    // The router drops unconfigured transports at send time, so the editor and
    // the summary line must not present them as channels that will deliver.
    final configured = ref.watch(configuredNotificationTransportsProvider);

    return matrixAsync.when(
      // A reload (the host's rows changed) keeps the editor on screen.
      skipLoadingOnReload: true,
      loading: () => const Padding(
        padding: EdgeInsets.all(24),
        child: Center(
            child: SkotiqMark(motion: SkotiqMarkMotion.loading, size: 36)),
      ),
      error: (e, _) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Could not load where alerts go.',
              style: SkotiqTypography.body.copyWith(
                color: colors.error,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              userFacingError(e),
              style: SkotiqTypography.caption.copyWith(
                color: colors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            SkotiqButton(
              key: const ValueKey('notification-routing-retry'),
              label: 'Retry',
              icon: LucideIcons.refreshCw,
              variant: ButtonVariant.secondary,
              size: ButtonSize.small,
              onPressed: () =>
                  ref.invalidate(notificationRoutingMatrixProvider),
            ),
          ],
        ),
      ),
      data: (matrix) => _build(context, ref, matrix, configured),
    );
  }

  Widget _build(
    BuildContext context,
    WidgetRef ref,
    NotificationRoutingMatrix matrix,
    Set<NotificationTransportKind> configured,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: NotificationsRows.whereAlertsGo.title,
          // What a linked client says in place of this page.
          standsInFor: const [
            NotificationsRows.setUpImagingComputer,
            NotificationsRows.emailWebhookTelegramDiscord,
          ],
          children: [
            SettingRow(
              title: NotificationsRows.sendAlerts.title,
              subtitle: NotificationsRows.sendAlerts.subtitle,
              trailing: SettingsSwitch(
                value: matrix.enabled,
                onChanged: (v) {
                  return ref
                      .read(notificationRoutingMatrixProvider.notifier)
                      .setEnabled(v);
                },
              ),
            ),
          ],
        ),
        SettingsSection(
          title: NotificationsRows.events.title,
          // The fields of the editor each event's Edit opens.
          standsInFor: const [
            NotificationsRows.send,
            NotificationsRows.mostPerHour,
            NotificationsRows.wait,
          ],
          children: [
            for (var i = 0; i < NotificationCategory.values.length; i++)
              _categoryRow(
                context,
                ref,
                NotificationCategory.values[i],
                matrix,
                configured,
              ),
          ],
        ),
        const _TransportsSection(),
      ],
    );
  }

  Widget _categoryRow(
    BuildContext context,
    WidgetRef ref,
    NotificationCategory category,
    NotificationRoutingMatrix matrix,
    Set<NotificationTransportKind> configured,
  ) {
    final rule = matrix.ruleFor(category);
    final sent = rule.enabled && rule.transports.isNotEmpty
        ? rule.transports.map((t) => _transportLabel(t, configured)).join(', ')
        : 'Not sent';
    final summary =
        category.alwaysShownInApp ? '$sent. Always shown in the app' : sent;

    return SettingRow(
      title: category.label,
      subtitle: summary,
      trailing: SkotiqButton(
        label: 'Edit',
        variant: ButtonVariant.ghost,
        size: ButtonSize.small,
        onPressed: () async {
          await showDialog<void>(
            context: context,
            builder: (_) => _CategoryEditorDialog(
              category: category,
              rule: rule,
              configuredTransports: configured,
              onSave: (updated) async {
                await ref
                    .read(notificationRoutingMatrixProvider.notifier)
                    .setRule(category, updated);
              },
            ),
          );
        },
      ),
    );
  }
}

/// Transport name as the routing surfaces must state it. A transport the
/// router would drop at send time (no SMTP host, no bot token, no broker) is
/// named as such, because selecting it changes nothing about what the operator
/// actually receives.
String _transportLabel(
  NotificationTransportKind kind,
  Set<NotificationTransportKind> configured,
) =>
    configured.contains(kind) ? kind.label : '${kind.label} (not set up)';

// Per-category editor dialog

/// The rows of this machine's own alert routing page: the events, the
/// transports and Home Assistant over this machine's broker.
/// This machine's own MQTT broker and Home Assistant rows; on a linked client
/// the imaging host's Home Assistant form, which holds its broker, is where
/// they are set.
final List<NotificationsRows> _localBrokerAndHomeAssistantRows = [
  for (final row in NotificationsRows.values)
    if (row.index >= NotificationsRows.mqttBroker.index &&
        row.index <= NotificationsRows.saveHomeAssistantConfig.index)
      row,
];

final List<NotificationsRows> _localRoutingRows = [
  for (final row in NotificationsRows.values)
    if (row.index >= NotificationsRows.sendAlerts.index &&
            row.index <= NotificationsRows.saveHomeAssistantConfig.index ||
        row == NotificationsRows.send ||
        row == NotificationsRows.mostPerHour ||
        row == NotificationsRows.wait)
      row,
];
