// What a backup whose settings predate the settings rules restores to: its
// retired keys are left out, and the rest of its settings come back as the
// backup holds them.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';

import 'backup_restore_support.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skotiq_old_settings_');
    addTearDown(() => dir.delete(recursive: true));
  });

  test(
    'a replace from a backup with retired keys and no rule markers',
    () async {
      final source = SkotiqDatabase.forTesting(
        NativeDatabase(File('${dir.path}/source.db')),
      );
      final settings = SettingsDao(source);
      await settings.setSettings({
        'cooling_behavior': 'On Connect',
        'af_failure_action': 'AbortAndPark',
        'image_grading_hfr_threshold_px': '3.5',
        'science.feature.sky_atlas': 'true',
        'only_in_backup': 'kept',
      });
      for (final key in const [
        'image_grading.relative_defaults_migrated',
        'science.sky_atlas.opt_in_migrated',
      ]) {
        await settings.deleteSetting(key);
      }
      final backupPath = '${dir.path}/old.skbackup';
      final made = await BackupService(
        database: source,
        logger: testLogger(dir),
        backupDirectoryProvider: () async => dir,
      ).createBackup(customPath: backupPath);
      expect(made.success, isTrue, reason: made.errorMessage);
      await source.close();

      final restored = await replacedDatabase(dir, backupPath, testLogger(dir));
      addTearDown(restored.close);
      final after = SettingsDao(restored);
      expect(await after.getSetting('cooling_behavior'), isNull);
      expect(await after.getSetting('af_failure_action'), isNull);
      expect(await after.getSetting('only_in_backup'), 'kept');
      expect(await after.getSetting('image_grading_hfr_threshold_px'), '3.5');
      expect(await after.getSetting('science.feature.sky_atlas'), 'true');
      expect(await after.getSetting('science.sky_atlas.off_notice'), isNull);
      expect(
        await after.getSetting('image_grading.relative_defaults_migrated'),
        'true',
      );
      expect(
        await after.getSetting('science.sky_atlas.opt_in_migrated'),
        'true',
      );
    },
  );
}
