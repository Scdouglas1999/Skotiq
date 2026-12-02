part of '../database.dart';

extension _SkotiqDatabaseMigrationV79 on SkotiqDatabase {
  /// Version 79 — the Guiding page's old dither and settle rows are dropped.
  /// Every dither, start of guiding and run reads the sequencer's dither rows.
  /// The keys are written out rather than read from the settings registry:
  /// this step must do tomorrow what it does today.
  Future<void> _upgradeSchemaV79(Migrator m, int from) async {
    if (from >= 79) return;
    for (final key in const [
      'dither_scale',
      'settle_threshold',
      'settle_timeout',
      'settle_time',
    ]) {
      await customStatement('DELETE FROM app_settings WHERE key = ?', [key]);
    }
  }
}
