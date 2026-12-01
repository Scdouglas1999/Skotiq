part of '../database.dart';

extension _SkotiqDatabaseMigrationV77 on SkotiqDatabase {
  /// Version 77 — `darkroom_jobs.kind` gains `delivery`. Before it a guided
  /// build's delivery borrowed `dawn` with no session; every session-less
  /// `dawn` row is one of those (a pass always names its session, and a
  /// session's jobs are deleted with it), so they become `delivery` rows.
  /// The rebuild makes the newest table, so it adds schema 78's column too.
  Future<void> _upgradeSchemaV77(Migrator m, int from) async {
    if (from >= 77 || !await _tableExists('darkroom_jobs')) return;
    await m.alterTable(
      TableMigration(darkroomJobs, newColumns: [darkroomJobs.payloadJson]),
    );
    await customStatement(
      "UPDATE darkroom_jobs SET kind = 'delivery' "
      "WHERE kind = 'dawn' AND session_id IS NULL",
    );
  }
}
