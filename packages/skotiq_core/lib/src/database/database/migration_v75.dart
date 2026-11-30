part of '../database.dart';

/// Before schema 75 a joined target was a contributions row whose `tile_id` held
/// `-targetId - 1` (so it could not collide with a HEALPix tile id) with
/// `joined`, `target_name`, `target_ra_deg` and `target_dec_deg` set; a left
/// target kept its row with `joined = 0`. Joined rows move; every negative row
/// leaves the contributions table. Where one target has joined rows at several
/// HEALPix orders, the service read the lowest order first and kept it, so that
/// is the row that moves.
const String _moveJoinedTargetRowsSql =
    'INSERT OR IGNORE INTO constellation_joined_targets '
    '(hub_key, target_id, name, ra_deg, dec_deg, updated_at) '
    'SELECT hub_key, -tile_id - 1, target_name, target_ra_deg, '
    'target_dec_deg, updated_at FROM constellation_contributions '
    'WHERE tile_id < 0 AND joined = 1 ORDER BY healpix_order';

extension _SkotiqDatabaseMigrationV75 on SkotiqDatabase {
  /// Version 75 — joined shared targets get their own table, and the
  /// contributions table is rebuilt without the four join columns.
  Future<void> _upgradeSchemaV75(Migrator m, int from) async {
    if (from >= 75 ||
        !await _tableExists(constellationContributions.actualTableName)) {
      return;
    }
    await m.createTable(constellationJoinedTargets);
    if (await _columnExists(
      constellationContributions.actualTableName,
      'joined',
    )) {
      await customStatement(_moveJoinedTargetRowsSql);
    }
    await customStatement(
      'DELETE FROM constellation_contributions WHERE tile_id < 0',
    );
    await m.alterTable(TableMigration(constellationContributions));
  }
}
