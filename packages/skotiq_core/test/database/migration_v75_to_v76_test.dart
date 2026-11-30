// Schema 76: the dark library's old auto-calibrate switch
// (`dark_library.auto_subtract`) is carried into `calibration.auto_calibrate`
// once and removed, and an upgrade no longer seeds it back.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart';

import '../services/backup_restore_support.dart';
import 'generated_schemas/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  Future<Map<String, String>> upgradeV75(Map<String, String> rows) async {
    final schema = await verifier.schemaAt(75);
    for (final MapEntry(:key, :value) in rows.entries) {
      schema.rawDatabase.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db.settingsDao.getAllSettings();
  }

  test('an upgrade does not seed the old switch back', () async {
    final after = await upgradeV75({'calibration.auto_calibrate': 'true'});
    expect(after.containsKey('dark_library.auto_subtract'), isFalse);
    expect(after['calibration.auto_calibrate'], 'true');
  });

  test('a profile that only has the old switch keeps its choice', () async {
    final on = await upgradeV75({'dark_library.auto_subtract': 'true'});
    expect(on['calibration.auto_calibrate'], 'true');
    expect(on.containsKey('dark_library.auto_subtract'), isFalse);
  });

  test('the old switch off, or unreadable, reads as off', () async {
    for (final value in const ['false', 'yes']) {
      final after = await upgradeV75({'dark_library.auto_subtract': value});
      expect(after['calibration.auto_calibrate'], 'false', reason: value);
      expect(after.containsKey('dark_library.auto_subtract'), isFalse);
    }
  });

  test('the current switch wins over the old one', () async {
    final after = await upgradeV75({
      'calibration.auto_calibrate': 'false',
      'dark_library.auto_subtract': 'true',
    });
    expect(after['calibration.auto_calibrate'], 'false');
    expect(after.containsKey('dark_library.auto_subtract'), isFalse);
  });

  test('a fresh install has no row for the old switch', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = await db.settingsDao.getAllSettings();
    expect(rows.containsKey('dark_library.auto_subtract'), isFalse);
  });

  test(
    'a restored backup that only has the old switch keeps its choice',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'skotiq_auto_subtract_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final source = SkotiqDatabase.forTesting(
        NativeDatabase(File('${dir.path}/source.db')),
      );
      await source.settingsDao.setSetting('dark_library.auto_subtract', 'true');
      await source.settingsDao.deleteSetting('calibration.auto_calibrate');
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
      final rows = await restored.settingsDao.getAllSettings();
      expect(rows['calibration.auto_calibrate'], 'true');
      expect(rows.containsKey('dark_library.auto_subtract'), isFalse);
    },
  );
}
