part of '../database.dart';

extension _SkotiqDatabaseMigrationV76 on SkotiqDatabase {
  /// Version 76 — the dark library's old auto-calibrate switch
  /// (`dark_library.auto_subtract`) is carried into `calibration.auto_calibrate`
  /// when that row is not set, and removed. The keys are written out rather
  /// than read from the settings registry: this step must do tomorrow what it
  /// does today.
  Future<void> _carryDarkLibraryAutoSubtractV76() async {
    const legacy = 'dark_library.auto_subtract';
    const current = 'calibration.auto_calibrate';
    final value = (await customSelect(
      'SELECT value FROM app_settings WHERE key = ?',
      variables: [Variable.withString(legacy)],
    ).getSingleOrNull())?.read<String>('value');
    if (value == null) return;
    await customStatement(
      'INSERT INTO app_settings (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO NOTHING',
      [current, value == 'true' ? 'true' : 'false'],
    );
    await customStatement('DELETE FROM app_settings WHERE key = ?', [legacy]);
  }
}
