// The Advanced group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `logs` Settings section.
enum LogsRows with SettingsRowEntry {
  entriesScreen(SettingsRowText('Entries on screen')),
  fullHistory(SettingsRowText('Full history')),
  logs(SettingsRowText('Logs'));

  const LogsRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `backup` Settings section.
enum BackupRows with SettingsRowEntry {
  backupRestore(SettingsRowText('Backup & restore')),
  autoSaveStatus(SettingsRowText('Auto-save status')),
  quickActions(SettingsRowText('Quick actions')),
  recentBackups(SettingsRowText('Recent backups')),
  backupSync(SettingsRowText('Backup & sync')),
  backupSyncImagingHost(SettingsRowText('Backup & Sync (imaging host)'));

  const BackupRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `captured-images` Settings section.
enum CapturedImagesRows with SettingsRowEntry {
  capturedImages(SettingsRowText('Captured images'));

  const CapturedImagesRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `replay-debug` Settings section.
enum ReplayDebugRows with SettingsRowEntry {
  replayDebug(SettingsRowText('Replay & debug')),
  logging(SettingsRowText('Logging')),
  replayDecisionLogging(
    SettingsRowText(
      'Replay decision logging',
      subtitle:
          'When enabled, every adaptive-exposure swap, trigger firing, frame accept or reject, and recovery step is recorded so the Replay screen can rebuild the night afterwards. Turning this off leaves past runs with almost no timeline. Only a stop you command yourself is always recorded.',
    ),
  ),
  retentionDays(
    SettingsRowText(
      'Retention (days)',
      subtitle: 'Decisions older than this are pruned daily. Range',
    ),
  ),
  maintenance(SettingsRowText('Maintenance')),
  settingsTesting(
    SettingsRowText.translated('settingsTesting', phoneOnly: true),
  ),
  demoRigTitle(SettingsRowText.translated('demoRigTitle', phoneOnly: true));

  const ReplayDebugRows(this.text);

  @override
  final SettingsRowText text;
}
