part of '../database.dart';

extension _SkotiqDatabaseMigrationV80 on SkotiqDatabase {
  /// Version 80 — stored names are spelled in American English: the safety
  /// acknowledgment setting and the canceled Darkroom job state. The
  /// `darkroom_jobs` rebuild carries the state for a table schema 78 or 79
  /// made; the schema 77 and 78 rebuilds carry it for older ones.
  Future<void> _upgradeSchemaV80(Migrator m, int from) async {
    if (from >= 80) return;
    for (final MapEntry(key: old, value: renamed)
        in kSettingKeysRenamedInV80.entries) {
      await customStatement(
        'UPDATE OR REPLACE app_settings SET key = ? WHERE key = ?',
        [renamed, old],
      );
    }
    if (from >= 78 && await _tableExists('darkroom_jobs')) {
      await m.alterTable(
        TableMigration(darkroomJobs, columnTransformer: _darkroomJobStateInV80),
      );
    }
  }

  Map<GeneratedColumn, Expression> get _darkroomJobStateInV80 => {
    darkroomJobs.state: CustomExpression<String>(darkroomJobStateInV80Sql),
  };
}
