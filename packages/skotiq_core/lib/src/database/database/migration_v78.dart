part of '../database.dart';

extension _SkotiqDatabaseMigrationV78 on SkotiqDatabase {
  /// Version 78 — one store for the Darkroom's jobs. `darkroom_jobs` gains
  /// `payload_json` and the `build` and `night_end` kinds; the master builds
  /// (`build_jobs.v1`) and night-end runs (`night_end_runs.v1`) move out of
  /// the `darkroom_state` documents into rows of their own, and
  /// `darkroom_state` is dropped.
  Future<void> _upgradeSchemaV78(Migrator m, int from) async {
    if (from >= 78) return;
    if (from == 77 && await _tableExists('darkroom_jobs')) {
      await m.alterTable(
        TableMigration(
          darkroomJobs,
          newColumns: [darkroomJobs.payloadJson],
          columnTransformer: _darkroomJobStateInV80,
        ),
      );
    }
    if (!await _tableExists('darkroom_state')) return;
    final documents = await customSelect(
      'SELECT "key", value FROM darkroom_state ORDER BY "key"',
    ).get();
    for (final document in documents) {
      for (final row in darkroomJobRowsOfLegacyState(
        document.read<String>('key'),
        document.read<String>('value'),
      )) {
        await customStatement(
          'INSERT INTO darkroom_jobs '
          '(${LegacyDarkroomJobRow.columns.join(', ')}) '
          'VALUES (${List.filled(LegacyDarkroomJobRow.columns.length, '?').join(', ')})',
          row.values,
        );
      }
    }
    await customStatement('DROP TABLE darkroom_state');
  }
}
