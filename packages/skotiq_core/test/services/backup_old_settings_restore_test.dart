// A backup's settings come back held to the settings rules an upgrade applies:
// retired keys are left out, and a backup from before the Your Sky and
// relative-grading rules comes back the way an upgrade would leave it, while
// one that went through them keeps the user's later choices.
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

  Future<String> backup(
    Map<String, String> rows, {
    required bool throughTheRules,
  }) async {
    final source = SkotiqDatabase.forTesting(
      NativeDatabase(File('${dir.path}/source.db')),
    );
    final settings = SettingsDao(source);
    await settings.setSettings(rows);
    if (!throughTheRules) {
      for (final key in const [
        'image_grading.relative_defaults_migrated',
        'science.sky_atlas.opt_in_migrated',
      ]) {
        await settings.deleteSetting(key);
      }
    }
    final backupPath = '${dir.path}/old.skbackup';
    final made = await BackupService(
      database: source,
      logger: testLogger(dir),
      backupDirectoryProvider: () async => dir,
    ).createBackup(customPath: backupPath);
    expect(made.success, isTrue, reason: made.errorMessage);
    await source.close();
    return backupPath;
  }

  test('a backup from before the rules comes back with them applied', () async {
    final path = await backup({
      'cooling_behavior': 'On Connect',
      'af_failure_action': 'AbortAndPark',
      'image_grading_hfr_threshold_px': '3.5',
      'image_grading_star_count_min': '25',
      'science.feature.sky_atlas': 'true',
      'only_in_backup': 'kept',
    }, throughTheRules: false);

    final restored = await replacedDatabase(dir, path, testLogger(dir));
    addTearDown(restored.close);
    final after = SettingsDao(restored);
    expect(await after.getSetting('cooling_behavior'), isNull);
    expect(await after.getSetting('af_failure_action'), isNull);
    expect(await after.getSetting('only_in_backup'), 'kept');
    expect(await after.getSetting('image_grading_hfr_threshold_px'), 'null');
    expect(await after.getSetting('image_grading_star_count_min'), '25');
    expect(await after.getSetting('science.feature.sky_atlas'), 'false');
    expect(await after.getSetting('science.sky_atlas.off_notice'), 'pending');
    expect(
      await after.getSetting('image_grading.relative_defaults_migrated'),
      'true',
    );
    expect(await after.getSetting('science.sky_atlas.opt_in_migrated'), 'true');
  });

  test('a backup that went through the rules keeps its choices', () async {
    final path = await backup({
      'image_grading_hfr_threshold_px': '3.5',
      'science.feature.sky_atlas': 'true',
    }, throughTheRules: true);

    final restored = await replacedDatabase(dir, path, testLogger(dir));
    addTearDown(restored.close);
    final after = SettingsDao(restored);
    expect(await after.getSetting('image_grading_hfr_threshold_px'), '3.5');
    expect(await after.getSetting('science.feature.sky_atlas'), 'true');
    expect(await after.getSetting('science.sky_atlas.off_notice'), isNull);
  });
}
