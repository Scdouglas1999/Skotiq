// Schema 74: the settings rules that ran on every open (retired keys pruned,
// Your Sky opt-in, relative grading) run once, as an upgrade step. A schema-73
// database comes out of the upgrade with the rows those rules left, and a
// database past schema 73 is never touched by them again.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';

import 'generated_schemas/schema.dart';

/// Settings rows of a schema-73 profile from before the rules: retired keys,
/// the old absolute grading defaults, Your Sky on through the old seed, and
/// rows the rules must not touch.
const _beforeTheRules = {
  'auto_save_sequences': 'true',
  'cooling_behavior': 'On Connect',
  'use_simulation_mode': 'false',
  'af_failure_action': 'AbortAndPark',
  'science.grading.auto_enabled': 'true',
  'image_grading_hfr_threshold_px': '3.5',
  'image_grading_eccentricity_threshold': '0.8',
  'image_grading_star_count_min': '10',
  'science.feature.sky_atlas': 'true',
  'autosave.sequence_enabled': 'false',
  'image_grading_mode': 'relative',
};

/// The same profile after it went through the rules once and the user then
/// chose an absolute limit equal to an old default and turned Your Sky on.
const _afterTheRulesAndAChoice = {
  'image_grading.relative_defaults_migrated': 'true',
  'science.sky_atlas.opt_in_migrated': 'true',
  'science.sky_atlas.off_notice': 'shown',
  'image_grading_hfr_threshold_px': '3.5',
  'image_grading_eccentricity_threshold': 'null',
  'image_grading_star_count_min': '25',
  'science.feature.sky_atlas': 'true',
};

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  Future<Map<String, String>> upgradeV73(Map<String, String> rows) async {
    final schema = await verifier.schemaAt(73);
    for (final MapEntry(:key, :value) in rows.entries) {
      schema.rawDatabase.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
    schema.rawDatabase.execute(
      "INSERT INTO targets (name, ra, dec) VALUES ('M 31', 0.712, 41.269)",
    );
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    expect(
      (await db.customSelect('SELECT name FROM targets').getSingle())
          .read<String>('name'),
      'M 31',
    );
    return db.settingsDao.getAllSettings();
  }

  test('a profile from before the rules gets what the rules did', () async {
    final after = await upgradeV73(_beforeTheRules);

    for (final key in const [
      'auto_save_sequences',
      'cooling_behavior',
      'use_simulation_mode',
      'af_failure_action',
      'science.grading.auto_enabled',
    ]) {
      expect(after.containsKey(key), isFalse, reason: '$key is retired');
    }
    expect(after['image_grading_hfr_threshold_px'], 'null');
    expect(after['image_grading_eccentricity_threshold'], 'null');
    expect(after['image_grading_star_count_min'], 'null');
    expect(after['image_grading.relative_defaults_migrated'], 'true');
    expect(after['science.feature.sky_atlas'], 'false');
    expect(after['science.sky_atlas.off_notice'], 'pending');
    expect(after['science.sky_atlas.opt_in_migrated'], 'true');
    expect(after['autosave.sequence_enabled'], 'false');
    expect(after['image_grading_mode'], 'relative');
  });

  test(
    'a profile that already went through the rules keeps its choices',
    () async {
      final after = await upgradeV73(_afterTheRulesAndAChoice);

      expect(after['image_grading_hfr_threshold_px'], '3.5');
      expect(after['image_grading_eccentricity_threshold'], 'null');
      expect(after['image_grading_star_count_min'], '25');
      expect(after['science.feature.sky_atlas'], 'true');
      expect(after['science.sky_atlas.off_notice'], 'shown');
    },
  );

  test('a fresh database ends with the rows the rules left on it', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = await db.settingsDao.getAllSettings();
    expect(settings['science.feature.sky_atlas'], 'false');
    expect(settings['science.sky_atlas.opt_in_migrated'], 'true');
    expect(settings['image_grading.relative_defaults_migrated'], 'true');
    expect(settings.containsKey('science.sky_atlas.off_notice'), isFalse);
  });

  test('the rules never run again on an upgraded database', () async {
    final dir = await Directory.systemTemp.createTemp('skotiq_v74_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/skotiq.db');
    final first = SkotiqDatabase.forTesting(NativeDatabase(file));
    await first.customStatement(
      "DELETE FROM app_settings WHERE key IN "
      "('image_grading.relative_defaults_migrated', "
      "'science.sky_atlas.opt_in_migrated')",
    );
    await first.settingsDao.setSettings({
      'cooling_behavior': 'On Connect',
      'image_grading_hfr_threshold_px': '3.5',
      'science.feature.sky_atlas': 'true',
    });
    final before = await first.settingsDao.getAllSettings();
    await first.close();

    final second = SkotiqDatabase.forTesting(NativeDatabase(file));
    addTearDown(second.close);
    expect(await second.settingsDao.getAllSettings(), before);
  });
}
