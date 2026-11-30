part of '../database.dart';

/// Keys that were seeded by an earlier build and no longer have an owner.
///
/// A retired key is worse than a missing one: nothing writes it, so it keeps
/// its stale seed value forever, while every `.skbackup` holds the whole
/// `app_settings` table and the settings snapshot serves it. Version 74 drops
/// them from every database, and a backup's settings are restored without
/// them.
const Set<String> kRetiredSettingKeys = {
  // Duplicated `autosave.sequence_enabled` with no UI, no reader, and the
  // opposite default.
  'auto_save_sequences',
  // Whether the cooler runs on connect is a per-profile decision
  // (`equipment_profiles.cool_on_connect`); this key had no reader that acted
  // on it, yet it shipped seeded 'On Connect'.
  'cooling_behavior',
  // Simulation mode is installed natively (debug builds only).
  'use_simulation_mode',
  // A failed autofocus never parks the rig or ends the run (owner decision
  // 2026-10-06), so there is no failure action left to choose.
  'af_failure_action',
  // The switch for the science pipeline's second frame grader: a frame's
  // verdict is the run's grader's alone.
  'science.grading.auto_enabled',
};

/// The rows that say a database went through the Your Sky and grading rules.
const List<String> _settingsRuleMarkersV74 = [
  'science.sky_atlas.opt_in_migrated',
  'image_grading.relative_defaults_migrated',
];

extension RestoredSettingsRules on SkotiqDatabase {
  /// Hold settings a backup restored to the rules an upgrade applies.
  ///
  /// [restoredKeys] are the rows the backup carried. A rule's marker the backup
  /// did not carry belongs to this database, not to the restored settings, so
  /// it is cleared and the rule judges the backup's rows: a backup from before
  /// a rule comes back the way an upgrade from its day would leave it, and one
  /// that went through the rule keeps the user's later choices.
  Future<void> applySettingsRulesToRestored(Set<String> restoredKeys) =>
      transaction(() async {
        for (final marker in _settingsRuleMarkersV74) {
          if (restoredKeys.contains(marker)) continue;
          await customStatement('DELETE FROM app_settings WHERE key = ?', [
            marker,
          ]);
        }
        await _applySettingsRulesV74();
        await _carryDarkLibraryAutoSubtractV76();
      });
}

extension _SkotiqDatabaseMigrationV74 on SkotiqDatabase {
  /// Version 74 — the settings rules that used to run on every open run once.
  ///
  /// Runs after the settings seed, on a fresh database as on an upgraded one,
  /// so both end with the rows the every-open rules left. The keys are
  /// written out rather than read from the settings registry: this step must
  /// do tomorrow what it does today.
  Future<void> _applySettingsRulesV74() async {
    await _pruneRetiredSettingsV74();
    await _skyAtlasOptInV74();
    await _gradingRelativeV74();
  }

  Future<String?> _storedSettingV74(String key) async => (await customSelect(
    'SELECT value FROM app_settings WHERE key = ?',
    variables: [Variable.withString(key)],
  ).getSingleOrNull())?.read<String>('value');

  Future<void> _upsertSettingV74(String key, String value) => customStatement(
    'INSERT INTO app_settings (key, value) VALUES (?, ?) '
    'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, value],
  );

  Future<void> _pruneRetiredSettingsV74() async {
    for (final key in kRetiredSettingKeys) {
      await customStatement('DELETE FROM app_settings WHERE key = ?', [key]);
    }
  }

  /// Your Sky became opt-in. A profile whose atlas switch is on only because
  /// the old default seeded it on is turned off, and a one-time notice is
  /// queued so the user hears about it and can turn it back on or delete the
  /// data. The seed never recorded whether the user chose the value, so every
  /// profile that predates the rule is treated as never having chosen. A
  /// profile that already went through the rule (its marker row is set) is
  /// left alone: turning Your Sky on afterwards was a real choice.
  Future<void> _skyAtlasOptInV74() async {
    const marker = 'science.sky_atlas.opt_in_migrated';
    if (await _storedSettingV74(marker) != null) return;
    final value = (await _storedSettingV74(
      'science.feature.sky_atlas',
    ))?.trim().toLowerCase();
    if (value != 'false') {
      await _upsertSettingV74('science.feature.sky_atlas', 'false');
      await _upsertSettingV74('science.sky_atlas.off_notice', 'pending');
    }
    await customStatement(
      'INSERT INTO app_settings (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO NOTHING',
      [marker, 'true'],
    );
  }

  /// Grading became relative by default (owner, 2026-11-16: "Skotiq should
  /// never run off absolutes by default, everything should be relative").
  /// The absolute limits a profile holds only because they were the old
  /// defaults (HFR 3.5 px, eccentricity 0.8, at least 10 stars) are turned
  /// off; any other value is the user's choice and is kept. A database whose
  /// marker row says it went through the rule is left alone.
  Future<void> _gradingRelativeV74() async {
    const marker = 'image_grading.relative_defaults_migrated';
    if (await _storedSettingV74(marker) == 'true') return;
    const oldAbsoluteDefaults = <String, double>{
      'image_grading_hfr_threshold_px': 3.5,
      'image_grading_eccentricity_threshold': 0.8,
      'image_grading_star_count_min': 10,
    };
    for (final MapEntry(:key, value: oldDefault)
        in oldAbsoluteDefaults.entries) {
      final value = await _storedSettingV74(key);
      if (value != null && double.tryParse(value.trim()) == oldDefault) {
        await customStatement(
          'UPDATE app_settings SET value = ? WHERE key = ?',
          ['null', key],
        );
      }
    }
    await _upsertSettingV74(marker, 'true');
  }
}
