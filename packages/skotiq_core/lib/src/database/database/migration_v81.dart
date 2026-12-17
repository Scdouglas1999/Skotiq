part of '../database.dart';

extension _SkotiqDatabaseMigrationV81 on SkotiqDatabase {
  /// Version 81 — Blind solve means "blind backup allowed" and is on by
  /// default.
  ///
  /// Every profile carries a `blind_solve` row, because the install seed
  /// wrote the old default `false` out. A row still as the seed wrote it is
  /// not a choice, so it takes the new default. The seed writes its rows one
  /// after another in one go, so such a row is as old as the rows next to it;
  /// a row the operator changed is newer than they are and is kept, as is any
  /// `true`.
  Future<void> _upgradeSchemaV81(Migrator m, int from) async {
    if (from >= 81) return;
    await customUpdate(
      "UPDATE app_settings SET value = 'true' "
      "WHERE key = 'blind_solve' "
      "AND LOWER(TRIM(value)) = 'false' "
      'AND updated_at <= 2 + ('
      '  SELECT MIN(n.updated_at) FROM app_settings n '
      "  WHERE n.key <> 'blind_solve' "
      '  AND n.id BETWEEN app_settings.id - 3 AND app_settings.id + 3'
      ')',
      updates: {appSettings},
      updateKind: UpdateKind.update,
    );
  }
}
