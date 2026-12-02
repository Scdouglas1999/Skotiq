// Integrations settings page: the bundled plugins (Discord, Pushover, Home
// Assistant, Weather Logger), with a link to Settings > Notification Routing,
// which is where observatory events reach Discord.
//
// Wiring (built on the registration/enablement providers, never reaching into
// plugin internals):
//   * `pluginRegistrationProvider` — ensures the bundled plugins are
//     registered into the host before we render. Read (not just watched) so a
//     registration failure surfaces as an error state rather than an empty page.
//   * `pluginHostProvider.pluginInfo` — the per-plugin name/description/enabled/
//     error snapshot rendered as rows.
//   * `pluginEnablementProvider` — the persisted enabled-set; toggling a
//     row calls `setEnabled(id, value)`, which drives the live host
//     (`PluginHost.setPluginEnabled`, running onEnable/onDisable and
//     registering/unregistering the plugin's sequence nodes) BEFORE persisting
//     the choice, so the running session and the saved state never diverge —
//     not this session, and not after a restart (the settings-backed
//     enablement store the entry point installs replays the same choice into
//     the registration pipeline at next launch).
//   * `pluginLastFiredProvider` — "last fired <relative time>" per plugin.
//
// Per-plugin configuration is written through the plugin's own public API
// (`configureConnection`) or, for Discord (whose real credential is a
// per-NODE webhook URL), through the live plugin `PluginContext.storage` so
// the value is available as a default + test target. Pushover sends with the
// Pushover credentials of Settings > Notifications, where Configure opens.
// Every failure surfaces via [ErrorDialog]; nothing is swallowed.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// http is a transitive dependency (via skotiq_plugins / skotiq_core).
// It is used only for the Discord test-send client-factory type, mirroring the
// plugin's own `http.Client Function()` seam.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'package:skotiq_core/providers.dart' show pluginEnablementProvider;
import 'package:skotiq_core/providers.dart'
    show
        hostAdminAccessProvider,
        hostSettingsStoreProvider,
        linkedHostPluginsProvider;
import 'package:skotiq_remote_protocol/wire.dart' show RemotePluginManifest;
import 'package:skotiq_core/settings.dart' show IntegrationsRows;
import 'widgets/admin_only.dart';

import '../../router/settings_sections.dart';
import 'widgets/settings_widgets.dart';
import '../../router/app_routes.dart';
import '../../utils/snackbar_helper.dart';
import 'settings_authority.dart';

part 'integrations_settings/plugin_rows.dart';
part 'integrations_settings/plugin_enable_switch.dart';
part 'integrations_settings/home_assistant_config_dialog.dart';
part 'integrations_settings/discord_config_dialog.dart';
part 'integrations_settings/host_plugins_section.dart';

/// Plugin-storage key holding the Discord plugin's default / test webhook URL.
///
/// The Discord plugin's real credential is per-NODE (each sequence node carries
/// its own webhook). This single key is a convenience: a default URL the
/// "Test send" button targets and that node editors can pre-fill. It lives in
/// the plugin's own [PluginContext.storage] so it travels with the plugin's
/// other settings.
const String kDiscordDefaultWebhookStorageKey = 'discord.defaultWebhookUrl';

/// Stable plugin ids for the three configurable bundled integrations.
const String kDiscordPluginId = 'com.skotiq.examples.discord_webhook';
const String kPushoverPluginId = 'com.skotiq.examples.pushover';
const String kHomeAssistantPluginId = 'com.skotiq.examples.home_assistant';

/// Integrations / Plugins settings page.
///
/// Renders the notification-routing cross-link and the bundled-plugin list.
/// Construct the standard way; tests inject [testHttpClientFactory] so the
/// Discord "Test send" exercises the real node execute path against a mocked
/// HTTP client without hitting the network.
class IntegrationsSettings extends ConsumerWidget {
  const IntegrationsSettings({
    super.key,
    this.testHttpClientFactory,
  });

  /// Optional HTTP client factory used only by the Discord "Test send" path.
  /// Null in production (a real [http.Client] is used). Tests pass a factory
  /// returning a mock client so the test-send asserts success/failure handling
  /// without network access.
  final http.Client Function()? testHttpClientFactory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Plugin code and credentials live on the process that executes the
    // sequence. A thin client must not register/configure a second local host
    // and imply those changes affect the remote rig.
    // Discord, Pushover and Home Assistant reach the host through the
    // Notifications page; an admin link turns the host's plugins on or off
    // here.
    if (ref.watch(settingsAuthorityProvider).isClient) {
      final linked = ref.watch(hostSettingsStoreProvider) != null;
      return SettingsPage(
        title: IntegrationsRows.integrations.title,
        description:
            'Plugin integrations execute on the connected imaging host.',
        children: [
          _NotificationCrossLinkSection(
            title: IntegrationsRows.discordPushoverHomeAssistant.title,
            subtitle: IntegrationsRows.discordPushoverHomeAssistant.subtitle!,
          ),
          if (!linked)
            SettingsSection(
              title: IntegrationsRows.imagingHost.title,
              children: [
                SettingRow(
                  title: IntegrationsRows.managedImagingHost.title,
                  subtitle: IntegrationsRows.managedImagingHost.subtitle,
                  trailing: const Icon(LucideIcons.lock, size: 16),
                  stackWhenNarrow: true,
                  // A linked imaging computer's plugins show here.
                  standsInFor: const [
                    IntegrationsRows.pluginsImagingComputer,
                    IntegrationsRows.turningPluginsOff,
                    ..._localPluginRows,
                  ],
                ),
              ],
            )
          else
            switch (ref.watch(hostAdminAccessProvider).valueOrNull) {
              true => const _HostPluginsSection(),
              false => SettingsSection(
                  title: IntegrationsRows.pluginsImagingComputer.title,
                  children: [
                    SettingRow(
                      title: IntegrationsRows.turningPluginsOff.title,
                      trailing: const AdminOnlyNotice(),
                      stackWhenNarrow: true,
                      standsInFor: const [
                        IntegrationsRows.imagingHost,
                        IntegrationsRows.managedImagingHost,
                        ..._localPluginRows,
                      ],
                    ),
                  ],
                ),
              // The host has not said yet whether this link may change them.
              null => SettingsSection(
                  title: IntegrationsRows.pluginsImagingComputer.title,
                  children: [
                    SettingRow(
                      title: IntegrationsRows.readingImagingComputer.title,
                      trailing: const SizedBox.shrink(),
                    ),
                  ],
                ),
            },
        ],
      );
    }

    // Ensure the bundled plugins are registered before we read host state.
    // A registration failure must NOT silently render an empty list — surface
    // it as an error state.
    final registration = ref.watch(pluginRegistrationProvider);

    return registration.when(
      loading: () => const SettingsLoadingState(
        message: 'Loading integrations…',
      ),
      error: (error, _) => SettingsErrorState(
        error: error,
        onRetry: () => ref.invalidate(pluginRegistrationProvider),
      ),
      data: (_) => _IntegrationsBody(
        testHttpClientFactory: testHttpClientFactory,
      ),
    );
  }
}

class _IntegrationsBody extends ConsumerWidget {
  const _IntegrationsBody({
    required this.testHttpClientFactory,
  });

  final http.Client Function()? testHttpClientFactory;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pluginHost = ref.watch(pluginHostProvider);
    final plugins = pluginHost.pluginInfo;
    final enabledSet = ref.watch(pluginEnablementProvider);
    final lastFired = ref.watch(pluginLastFiredProvider);

    return SettingsPage(
      title: IntegrationsRows.integrations.title,
      description:
          'Connect Skotiq to outside services. Route observatory events to '
          'chat and push, and manage the bundled plugins that add sequence '
          'nodes for Discord, Pushover, and Home Assistant.',
      children: [
        _NotificationCrossLinkSection(
          title: IntegrationsRows.sendRunEventsDiscord.title,
          subtitle: IntegrationsRows.sendRunEventsDiscord.subtitle!,
          standsInFor: const [IntegrationsRows.discordPushoverHomeAssistant],
        ),
        _PluginsSection(
          plugins: plugins,
          enabledSet: enabledSet,
          lastFired: lastFired,
          testHttpClientFactory: testHttpClientFactory,
        ),
      ],
    );
  }
}

/// This machine's plugin list and the fields its plugins configure.
const _localPluginRows = [
  IntegrationsRows.plugins,
  IntegrationsRows.baseUrl,
  IntegrationsRows.longLivedAccessToken,
  IntegrationsRows.defaultTestWebhookUrl,
];
