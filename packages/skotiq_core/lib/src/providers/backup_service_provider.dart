import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'database_provider.dart';
import 'darkroom_build_jobs_provider.dart';
import 'night_end/night_end_runner_provider.dart';
import 'app_version_provider.dart';
import 'backend_provider.dart' show isRemoteClientProvider;
import '../services/backup_service.dart';
import 'logging_service_provider.dart';
import 'plate_solve_service_provider.dart';
import 'settings_provider.dart'
    show appSettingsProvider, plateSolverPreferenceRows;
import 'profiles_provider.dart' show equipmentProfilesProvider;
import 'sequence/sequence_catalog_sync.dart' show savedSequencesProvider;
import 'sequence/sequence_progress.dart' show sequenceExecutionStateProvider;
import 'rig_activity.dart' show RigRead, rigHeldBy;
import '../models/rig_activity.dart';
import '../models/sequence/sequence_models.dart';

/// The activity a backup restore started now would wait for, or null: any
/// activity holding the rig, or a run still writing its records.
RigActivity? restoreHeldBy(RigRead read) =>
    rigHeldBy(read) ??
    (read(sequenceExecutionStateProvider).isBusy ? RigActivity.sequence : null);

final backupServiceProvider = Provider<BackupService>(
  (ref) =>
      backupServiceFor(ref, appVersion: ref.watch(appVersionProvider).version),
);

/// The backup service of this process, writing its backups to
/// [backupDirectory] when given.
BackupService backupServiceFor(
  Ref ref, {
  String? appVersion,
  Future<Directory> Function()? backupDirectory,
}) {
  final database = ref.watch(databaseProvider);
  final logger = ref.watch(loggingServiceProvider);

  return BackupService(
    database: database,
    logger: logger,
    appVersion: appVersion,
    backupDirectoryProvider: backupDirectory,
    // The plate-solver settings are copies of this computer's native
    // preference. A backup carries none when it cannot be read (a restore
    // would set values nobody chose), nor on a client launch, whose
    // preference is its host's, linked or not.
    solverSettingRows: () async {
      if (ref.read(isRemoteClientProvider)) return const {};
      try {
        return plateSolverPreferenceRows(
          await ref.read(plateSolveServiceProvider).getConfig(),
        );
      } on Object catch (error) {
        logger.warning(
          'The plate-solver preference could not be read; the backup carries '
          'no solver settings, so restoring it leaves the solver as it is: '
          '$error',
          source: 'BackupService',
        );
        return const {};
      }
    },
    restoreHeldBy: () => restoreHeldBy(ref.read),
    // A merge wrote to the database under this process's cached settings
    // snapshot, which every later settings write persists whole, so the
    // snapshot is read again before the restore reports done.
    reloadRestored: () async {
      ref
        ..invalidate(appSettingsProvider)
        ..invalidate(equipmentProfilesProvider)
        ..invalidate(savedSequencesProvider);
      // The builds and night-end runs this process holds are saved whole
      // on every change, so they read what the merge added first.
      if (ref.exists(darkroomBuildJobsProvider)) {
        await ref.read(darkroomBuildJobsProvider.notifier).reloadSaved();
      }
      if (ref.exists(nightEndRunnerProvider)) {
        await ref.read(nightEndRunnerProvider).reloadSaved();
      }
      try {
        await ref.read(appSettingsProvider.future);
        return true;
      } on Object catch (error) {
        logger.error(
          'Restore succeeded but the settings cache could not be reloaded: '
          '$error. Restart before the next run: a settings write would '
          'otherwise persist the pre-restore snapshot.',
          source: 'BackupService',
        );
        return false;
      }
    },
  );
}
