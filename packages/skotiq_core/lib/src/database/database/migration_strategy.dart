part of '../database.dart';

extension _SkotiqDatabaseMigration on SkotiqDatabase {
  MigrationStrategy _buildMigrationStrategy() {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        // One transaction for the whole fresh-install schema, with the schema
        // version stamped inside it. Drift runs `onCreate` in auto-commit and
        // writes `user_version` only after the callback returns, so a process
        // killed part-way through would leave committed tables under version
        // 0; the next open would re-enter this callback and fail on the first
        // duplicate `CREATE INDEX`, on every launch after. Committing tables
        // and version together leaves the file either empty or complete.
        await customStatement('BEGIN');
        try {
          await _createSchema(m);
          // Inside the transaction on purpose. Drift writes the same value
          // again once this callback returns; that repeat is a no-op.
          await customStatement('PRAGMA user_version = $schemaVersion');
          await customStatement('COMMIT');
        } catch (error, stackTrace) {
          try {
            await customStatement('ROLLBACK');
          } catch (rollbackError) {
            // The original failure is the one the operator has to see, so it
            // is what propagates. A rollback that ITSELF fails means a
            // partial schema may survive on disk, which the next launch's
            // pre-flight then moves aside — say so rather than lose it.
            // ignore: avoid_print
            print(
              '[skotiq_db] WARNING: rolling back an interrupted schema '
              'creation failed: $rollbackError',
            );
          }
          Error.throwWithStackTrace(error, stackTrace);
        }
      },
      beforeOpen: (details) async {
        await customStatement('PRAGMA foreign_keys = ON');

        // A solved row's scalar rotation must agree with its own CD matrix;
        // rows written before the parser handled mirrored frames do not.
        // Skip on freshly created databases (no rows exist yet).
        if (!details.wasCreated) {
          final rotationsRepaired = await repairSolvedRotationFromCd(this);
          if (rotationsRepaired > 0) {
            // ignore: avoid_print
            print(
              '[skotiq_db] Rewrote the solved rotation of $rotationsRepaired '
              "frame${rotationsRepaired == 1 ? '' : 's'} to match "
              'the stored CD matrix.',
            );
          }
        }
      },
      onUpgrade: (Migrator m, int from, int to) async {
        // One transaction for the whole upgrade, with the schema version
        // stamped inside it, for the reason `onCreate` gives: drift runs
        // `onUpgrade` in auto-commit and writes `user_version` after the
        // callback, so a kill part-way through would leave a file half at the
        // new schema and labeled with the old version, and the rebuild steps
        // are not re-runnable over that.
        //
        // Drift's `transaction()` rather than a raw `BEGIN`: the chain reaches
        // `Migrator.alterTable`, which opens a transaction of its own for
        // SQLite's table rebuild. A raw `BEGIN` is invisible to drift, which
        // would then issue a second `BEGIN` that SQLite rejects; through
        // `transaction()` drift nests the inner one as a savepoint.
        //
        // The pre-upgrade copy is taken first and outside the transaction:
        // `VACUUM INTO` cannot run inside one.
        await _writePreMigrationBackup(from);

        await transaction(() async {
          await _runUpgrade(m, from);
          // Inside the transaction on purpose. Drift writes the same value
          // again once this callback returns; that repeat is a no-op.
          await customStatement('PRAGMA user_version = $schemaVersion');
        });
      },
    );
  }

  /// Every step of the upgrade chain, in version order.
  Future<void> _runUpgrade(Migrator m, int from) async {
    await _upgradeSchemaV2ToV17(m, from);
    await _upgradeSchemaV18ToV22(m, from);
    await _upgradeSchemaV23ToV31(m, from);
    await _upgradeSchemaV32ToV40(m, from);
    await _upgradeSchemaV41(m, from);
    await _upgradeSchemaV42(m, from);
    await _upgradeSchemaV43(m, from);
    await _upgradeSchemaV44(m, from);
    await _upgradeSchemaV45(m, from);
    await _upgradeSchemaV46(m, from);
    await _upgradeSchemaV47(m, from);
    await _upgradeSchemaV48(m, from);
    await _upgradeSchemaV49(m, from);
    await _upgradeSchemaV50(m, from);
    await _upgradeSchemaV51(m, from);
    await _upgradeSchemaV52(m, from);
    await _upgradeSchemaV53(m, from);
    await _upgradeSchemaV54(m, from);
    await _upgradeSchemaV55(m, from);
    await _upgradeSchemaV56(m, from);
    await _upgradeSchemaV57(m, from);
    await _upgradeSchemaV58(m, from);
    await _upgradeSchemaV59(m, from);
    await _upgradeSchemaV60(m, from);
    await _upgradeSchemaV61(m, from);
    await _upgradeSchemaV62(m, from);
    await _upgradeSchemaV63(m, from);
    await _upgradeSchemaV64(m, from);
    await _upgradeSchemaV65(m, from);
    await _upgradeSchemaV67(m, from);
    await _upgradeSchemaV68(m, from);
    await _upgradeSchemaV69(m, from);
    await _upgradeSchemaV70(m, from);
    await _upgradeSchemaV71(m, from);
    await _upgradeSchemaV72(m, from);
    await _upgradeSchemaV75(m, from);
    await _upgradeSchemaV77(m, from);
    await _upgradeSchemaV78(m, from);
    await _upgradeSchemaV79(m, from);
    await _upgradeSchemaV80(m, from);
    await _upgradeSchemaV81(m, from);

    // Whatever the steps above did not create: a table or index declared in
    // drift needs no step of its own to reach an upgraded database.
    await _createMissing(
      m,
      allSchemaEntities,
      keepGoingPastIndexFailures: true,
    );
    await _ensureDefaultSettings();
    if (from < 74) await _applySettingsRulesV74();
    if (from < 76) await _carryDarkLibraryAutoSubtractV76();
  }

  /// A fresh install's schema: everything drift declares, the settings seed
  /// and the settings rules of schema 74.
  Future<void> _createSchema(Migrator m) async {
    await m.createAll();
    await _ensureDefaultSettings();
    await _applySettingsRulesV74();
  }
}
