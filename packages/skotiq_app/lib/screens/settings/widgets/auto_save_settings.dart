import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/settings.dart' show FilesStorageRows;

import '../../../router/app_routes.dart';
import '../../../router/settings_sections.dart';
import 'settings_widgets.dart';
import '../../../utils/snackbar_helper.dart';
import 'admin_only.dart';
import '../settings_authority.dart';

/// Auto-save configuration settings page.
class AutoSaveSettings extends ConsumerStatefulWidget {
  const AutoSaveSettings({
    super.key,
  });

  @override
  ConsumerState<AutoSaveSettings> createState() => _AutoSaveSettingsState();
}

class _AutoSaveSettingsState extends ConsumerState<AutoSaveSettings> {
  bool _isSavingNow = false;

  Future<void> _updateConfig(
    AutoSaveService service, {
    Duration? sequenceInterval,
    bool? sequenceEnabled,
    Duration? backupInterval,
    bool? backupEnabled,
    int? maxBackups,
  }) async {
    // [service] is the instance `autoSaveLifecycleProvider` hydrated, so
    // `config` here is what is on disk. Taking it from the raw
    // `autoSaveServiceProvider` instead meant copyWith started from the
    // compiled-in defaults, and `_persistAutoSaveConfig` — which rewrites all
    // five `autosave.*` keys — then wrote those defaults over the operator's
    // saved values: changing the backup interval silently turned sequence
    // auto-save back off and reset the retention count.
    final newConfig = service.config.copyWith(
      sequenceInterval: sequenceInterval,
      sequenceEnabled: sequenceEnabled,
      backupInterval: backupInterval,
      backupEnabled: backupEnabled,
      maxBackups: maxBackups,
    );
    try {
      await service.updateConfig(newConfig);
      if (mounted) setState(() {});
    } catch (error) {
      // updateConfig persists before restarting timers. A timer-restart error
      // can therefore occur after the new object has become authoritative;
      // only ask the shared control to roll back when the service rejected the
      // configuration itself.
      final wasApplied = identical(service.config, newConfig);
      if (mounted) {
        setState(() {});
        context.showErrorSnackBar(
          wasApplied
              ? 'Backup schedule saved, but the auto-save service reported: '
                  '${userFacingError(error)}'
              : 'Could not save backup schedule: ${userFacingError(error)}',
        );
      }
      if (!wasApplied) throw SettingWriteHandled(error);
    }
  }

  Future<void> _saveNow(AutoSaveService service) async {
    setState(() => _isSavingNow = true);
    try {
      final result = await service.backupNow();
      if (!result.success) {
        throw StateError(result.errorMessage ?? 'Backup failed');
      }
      if (mounted) context.showSuccessSnackBar('Backup created successfully');
    } catch (error) {
      if (mounted) {
        context.showErrorSnackBar('Backup failed: ${userFacingError(error)}');
      }
    } finally {
      if (mounted) {
        setState(() => _isSavingNow = false);
      }
    }
  }

  String _formatDateTime(DateTime? dt) =>
      dt == null ? 'Never' : RelativeTime.ago(dt);

  String _formatNextSave(DateTime? lastSave, Duration interval) {
    if (lastSave == null) return 'Pending';
    final next = lastSave.add(interval);
    final now = DateTime.now();
    if (next.isBefore(now)) return 'Imminent';
    final diff = next.difference(now);
    if (diff.inSeconds < 60) return 'In ${diff.inSeconds}s';
    if (diff.inMinutes < 60) return 'In ${diff.inMinutes}m';
    return 'In ${diff.inHours}h';
  }

  @override
  Widget build(BuildContext context) {
    // The client ROLE, not the live connection. `main.dart` starts
    // `autoSaveLifecycleProvider` only when `remoteTarget == null`, so a
    // desktop launched with `--remote-host` never schedules backups at all —
    // yet on the connection-shaped gate this page rendered the full editor for
    // the whole pre-handshake window and after every drop, writing `autosave.*`
    // into the client's own database and starting, from the settings screen, a
    // service the entry point deliberately declined to start for this role.
    final isRemoteClient = ref.watch(settingsAuthorityProvider).isClient;

    if (isRemoteClient) {
      // Linked, the schedule is the imaging host's rows, which the running
      // host follows. Its backups are made and restored in Backup & restore.
      final linked = ref.watch(hostSettingsStoreProvider) != null;
      return SettingsPage(
        title: FilesStorageRows.automaticBackups.title,
        description: 'Backups run on the imaging host',
        children: [
          if (linked) const _HostBackupSchedule(),
          SettingsSection(
            title:
                linked ? 'Backups of the imaging host' : 'Host-owned setting',
            children: [
              SettingRow(
                title: linked
                    ? 'Make or restore a backup'
                    : 'Configure on the host',
                subtitle: linked
                    ? 'The imaging computer keeps its backups. Make one now '
                        'or restore one in Backup & restore.'
                    : 'How often the imaging computer backs itself up '
                        'is set here once this app is linked to it. Its '
                        'backups can be made and restored in Backup & restore.',
                stackWhenNarrow: true,
                // The schedule this machine keeps when it is the rig.
                standsInFor: const [
                  FilesStorageRows.automaticBackups,
                  FilesStorageRows.sequenceAutoSave,
                  FilesStorageRows.enableSequenceAutoSave,
                  FilesStorageRows.sequenceSaveInterval,
                  FilesStorageRows.enableAutomaticBackups,
                  FilesStorageRows.backupInterval,
                  FilesStorageRows.maximumBackups,
                  FilesStorageRows.status,
                  FilesStorageRows.lastBackup,
                ],
                trailing: SkotiqButton(
                  key: const ValueKey('autoSave.openBackups'),
                  label: 'Open Backup & restore',
                  icon: LucideIcons.arrowUpRight,
                  variant: ButtonVariant.secondary,
                  size: settingsActionButtonSize(context),
                  onPressed: () =>
                      openSettings(context, SettingsSectionId.backup),
                ),
              ),
            ],
          ),
        ],
      );
    }

    // Depend on the LIFECYCLE provider, not the raw service. Only the
    // lifecycle provider loads the persisted `autosave.*` keys and calls
    // `start(config, lastBackup)`; the raw `autoSaveServiceProvider` hands back
    // whatever instance the last backend swap built, whose config is the
    // compiled-in defaults and whose status says the machine has never been
    // backed up. Rendering that instance is what made this page contradict
    // Settings > Backup & Restore on the same second.
    return ref.watch(autoSaveLifecycleProvider).when(
          loading: () => const SettingsLoadingState(),
          error: (error, stackTrace) => SettingsErrorState(
            error: error,
            onRetry: () => ref.invalidate(autoSaveLifecycleProvider),
          ),
          data: (service) => _buildConfigured(context, service),
        );
  }

  Widget _buildConfigured(BuildContext context, AutoSaveService service) {
    final colors = SkotiqColors.of(context);
    final config = service.config;
    // `autoSaveStatusProvider` backfills `lastBackup` from the persisted
    // `autosave.last_backup_at` whenever the live instance does not know it —
    // the same source Backup & Restore reads, so the two surfaces cannot
    // disagree. Until its first event arrives, the hydrated service's own
    // status is already truthful.
    final status =
        ref.watch(autoSaveStatusProvider).valueOrNull ?? service.status;

    return SettingsPage(
      title: FilesStorageRows.automaticBackups.title,
      description: 'Schedule recurring backups of Skotiq data',
      children: [
        SettingsSection(
          title: FilesStorageRows.sequenceAutoSave.title,
          children: [
            SettingRow(
              title: FilesStorageRows.enableSequenceAutoSave.title,
              subtitle: FilesStorageRows.enableSequenceAutoSave.subtitle,
              trailing: SettingsSwitch(
                value: config.sequenceEnabled,
                onChanged: (value) =>
                    _updateConfig(service, sequenceEnabled: value),
              ),
            ),
            SettingRow(
              title: FilesStorageRows.sequenceSaveInterval.title,
              subtitle: FilesStorageRows.sequenceSaveInterval.subtitle,
              trailing: SettingsNumberInput(
                // The persisted config is the authority for these fields; the
                // input seeds itself from it and re-seeds when the service
                // instance changes, so the box can never show a default the
                // host is not actually running.
                authoritativeValue:
                    config.sequenceInterval.inMinutes.toDouble(),
                authorityKey: service,
                suffix: 'min',
                min: 1,
                max: 60,
                decimals: 0,
                onChanged: (value) => _updateConfig(
                  service,
                  sequenceInterval: Duration(minutes: value.round()),
                ),
              ),
            ),
          ],
        ),

        // Backup section
        SettingsSection(
          title: FilesStorageRows.automaticBackups.title,
          children: [
            SettingRow(
              title: FilesStorageRows.enableAutomaticBackups.title,
              subtitle: FilesStorageRows.enableAutomaticBackups.subtitle,
              trailing: SettingsSwitch(
                value: config.backupEnabled,
                onChanged: (value) =>
                    _updateConfig(service, backupEnabled: value),
              ),
            ),
            SettingRow(
              title: FilesStorageRows.backupInterval.title,
              subtitle: FilesStorageRows.backupInterval.subtitle,
              trailing: SettingsNumberInput(
                authoritativeValue: config.backupInterval.inHours.toDouble(),
                authorityKey: service,
                suffix: 'hrs',
                min: 1,
                max: 168,
                decimals: 0,
                onChanged: (value) => _updateConfig(
                  service,
                  backupInterval: Duration(hours: value.round()),
                ),
              ),
            ),
            SettingRow(
              title: FilesStorageRows.maximumBackups.title,
              subtitle: FilesStorageRows.maximumBackups.subtitle,
              trailing: SettingsNumberInput(
                authoritativeValue: config.maxBackups.toDouble(),
                authorityKey: service,
                suffix: '',
                min: 1,
                max: 50,
                decimals: 0,
                onChanged: (value) => _updateConfig(
                  service,
                  maxBackups: value.round(),
                ),
              ),
            ),
          ],
        ),

        // Status section
        SettingsSection(
          title: FilesStorageRows.status.title,
          children: [
            SettingRow(
              title: FilesStorageRows.lastBackup.title,
              subtitle: _formatDateTime(status.lastBackup),
              trailing: status.isBackingUp
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: SkotiqSpinner(size: 18, color: colors.primary),
                    )
                  : Text(
                      _formatNextSave(
                        status.lastBackup,
                        config.backupInterval,
                      ),
                      style: SkotiqTypography.caption.copyWith(
                        color: colors.textMuted,
                      ),
                    ),
            ),
            if (status.lastError != null)
              SettingRow(
                title: FilesStorageRows.lastError.title,
                subtitle: status.lastError,
                trailing: const SizedBox.shrink(),
              ),
            // Save Now button row
            SettingsItem(
              child: Row(
                children: [
                  SkotiqButton(
                    label: 'Back up now',
                    icon: LucideIcons.save,
                    size: settingsActionButtonSize(context),
                    isLoading: _isSavingNow,
                    onPressed: _isSavingNow ? null : () => _saveNow(service),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    'Creates a full backup immediately',
                    style: SkotiqTypography.caption.copyWith(
                      color: colors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The imaging host's backup schedule, edited in its settings rows from a
/// linked client.
class _HostBackupSchedule extends ConsumerStatefulWidget {
  const _HostBackupSchedule();

  @override
  ConsumerState<_HostBackupSchedule> createState() =>
      _HostBackupScheduleState();
}

class _HostBackupScheduleState extends ConsumerState<_HostBackupSchedule> {
  @override
  void initState() {
    super.initState();
    // The rows are a snapshot of the host's; fetch them again so the page
    // opens on what the host holds now.
    ref.read(hostSettingsStoreProvider)?.refresh();
  }

  Future<void> _save({
    bool? backupEnabled,
    Duration? backupInterval,
    int? maxBackups,
  }) async {
    await saveBackupSchedule(
      ref.read(settingsDaoProvider),
      backupEnabled: backupEnabled,
      backupInterval: backupInterval,
      maxBackups: maxBackups,
    );
    ref.invalidate(storedBackupScheduleProvider);
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = hostRefusesAdminOnly(ref);
    final async = ref.watch(storedBackupScheduleProvider);
    final config = async.valueOrNull;
    if (config == null) {
      return SettingsSection(
        title: FilesStorageRows.automaticBackups.title,
        children: [
          SettingRow(
            title: async.hasError
                ? 'Could not read the schedule of the imaging computer'
                : 'Reading the schedule of the imaging computer…',
            subtitle: async.hasError ? userFacingError(async.error!) : null,
            trailing: async.hasError
                ? SkotiqButton(
                    label: 'Retry',
                    variant: ButtonVariant.secondary,
                    size: ButtonSize.small,
                    onPressed: () =>
                        ref.invalidate(storedBackupScheduleProvider),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      );
    }
    return SettingsSection(
      title: FilesStorageRows.automaticBackups.title,
      children: [
        SettingRow(
          title: FilesStorageRows.enableAutomaticBackupsImagingComputer.title,
          subtitle:
              FilesStorageRows.enableAutomaticBackupsImagingComputer.subtitle,
          trailing: AdminOnlyControl(
            child: SettingsSwitch(
              value: config.backupEnabled,
              onChanged: (value) => _save(backupEnabled: value),
            ),
          ),
        ),
        SettingRow(
          title: FilesStorageRows.backupInterval.title,
          subtitle: FilesStorageRows.backupInterval.subtitle,
          trailing: AdminOnlyControl(
            child: SettingsNumberInput(
              authoritativeValue: config.backupInterval.inHours.toDouble(),
              suffix: 'hrs',
              min: 1,
              max: 168,
              decimals: 0,
              onChanged: (value) => _save(
                backupInterval: Duration(hours: value.round()),
              ),
            ),
          ),
        ),
        SettingRow(
          title: FilesStorageRows.maximumBackups.title,
          subtitle: FilesStorageRows.maximumBackups.subtitle,
          trailing: AdminOnlyControl(
            child: SettingsNumberInput(
              authoritativeValue: config.maxBackups.toDouble(),
              suffix: '',
              min: 1,
              max: 50,
              decimals: 0,
              onChanged: (value) => _save(maxBackups: value.round()),
            ),
          ),
        ),
        if (readOnly)
          SettingRow(
            title: FilesStorageRows.keptImagingComputer.title,
            trailing: const AdminOnlyNotice(),
            stackWhenNarrow: true,
          ),
      ],
    );
  }
}
