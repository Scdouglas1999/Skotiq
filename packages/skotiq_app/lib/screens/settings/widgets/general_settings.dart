import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show GeneralRows;

import '../../../localization/skotiq_localizations.dart';
import 'settings_widgets.dart';
import '../settings_authority.dart';

class GeneralSettings extends ConsumerWidget {
  const GeneralSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final isRemoteMode = ref.watch(settingsAuthorityProvider).isLinked;
    final l10n = context.l10n;

    return settingsAsync.when(
      loading: () => const SettingsLoadingState(),
      error: (error, stack) => SettingsErrorState(
        error: error,
        onRetry: () => ref.invalidate(appSettingsProvider),
      ),
      data: (settings) => SettingsPage(
        title: l10n.text(GeneralRows.pageTitle.title),
        description: l10n.text('generalDescription'),
        children: [
          SettingsSection(
            title: l10n.text(GeneralRows.startup.title),
            // Linked, the window rows are the imaging host's own.
            standsInFor: isRemoteMode
                ? const [
                    GeneralRows.startMinimized,
                    GeneralRows.behavior,
                    GeneralRows.confirmBeforeClosing,
                  ]
                : const [],
            children: [
              // `start_minimized` is intentionally non-remotable (host-only);
              // hide the row over a remote session so it can't throw.
              if (!isRemoteMode)
                SettingRow(
                  title: l10n.text(GeneralRows.startMinimized.title),
                  subtitle: l10n.text(GeneralRows.startMinimized.subtitle!),
                  trailing: SettingsSwitch(
                    value: settings.startMinimized,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setStartMinimized(value);
                    },
                  ),
                ),
              SettingRow(
                title: l10n.text(GeneralRows.autoConnect.title),
                subtitle: l10n.text(GeneralRows.autoConnect.subtitle!),
                trailing: SettingsSwitch(
                  value: settings.autoConnectEquipment,
                  onChanged: (value) {
                    return ref
                        .read(appSettingsProvider.notifier)
                        .setAutoConnectEquipment(value);
                  },
                ),
              ),
            ],
          ),
          // `confirm_before_closing` is intentionally non-remotable
          // (host-only); hide it over a remote session. Language is on the
          // Appearance page: each device keeps its own.
          if (!isRemoteMode)
            SettingsSection(
              title: l10n.text(GeneralRows.behavior.title),
              children: [
                SettingRow(
                  title: l10n.text(GeneralRows.confirmBeforeClosing.title),
                  subtitle:
                      l10n.text(GeneralRows.confirmBeforeClosing.subtitle!),
                  trailing: SettingsSwitch(
                    value: settings.confirmBeforeClosing,
                    onChanged: (value) {
                      return ref
                          .read(appSettingsProvider.notifier)
                          .setConfirmBeforeClosing(value);
                    },
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
