// Schema 77: `darkroom_jobs.kind` gains `delivery`, and the session-less `dawn`
// rows a guided build's delivery used to borrow become `delivery` rows. The
// table is rebuilt for the CHECK, so the delivery journal under it must survive.
import 'package:drift/drift.dart' show Variable;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/models/darkroom/darkroom_job.dart';

import 'generated_schemas/schema.dart';

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  Future<SkotiqDatabase> upgradeV76() async {
    final schema = await verifier.schemaAt(76);
    final raw = schema.rawDatabase;
    raw.execute(
      "INSERT INTO imaging_sessions (id, start_time, status) "
      "VALUES (7, 1000, 'completed')",
    );
    raw.execute(
      'INSERT INTO delivery_targets (id, name, kind, created_at, updated_at) '
      "VALUES (1, 'NAS', 'watched_folder', 1, 1)",
    );
    const insertJob =
        'INSERT INTO darkroom_jobs '
        '(id, session_id, kind, state, progress, note, attempts, created_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)';
    raw.execute(insertJob, [
      10,
      null,
      'dawn',
      'done',
      1.0,
      'Guided master build delivery: M31',
      1,
      2000,
    ]);
    raw.execute(insertJob, [
      11,
      7,
      'dawn',
      'queued',
      0.0,
      'Queued by the dawn autopilot',
      0,
      2001,
    ]);
    raw.execute(insertJob, [12, 7, 'manual', 'failed', 0.4, null, 2, 2002]);
    for (final file in ['m31_L.fits', 'm31_R.fits']) {
      raw.execute(
        'INSERT INTO delivery_journal '
        '(target_id, job_id, file_path, bytes, state, attempts, created_at, '
        'updated_at) VALUES (1, 10, ?, 100, ?, 1, 3000, 3000)',
        [file, 'retrying'],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db;
  }

  test('a borrowed dawn row with no session becomes a delivery row', () async {
    final db = await upgradeV76();
    final delivery = await db.darkroomJobsDao.getById(10);
    expect(delivery!.kind, DarkroomJobKind.delivery);
    expect(delivery.sessionId, isNull);
    expect(delivery.state, DarkroomJobState.done);
    expect(delivery.note, 'Guided master build delivery: M31');
    expect(delivery.attempts, 1);
  });

  test('passes that name a session keep their kind', () async {
    final db = await upgradeV76();
    expect((await db.darkroomJobsDao.getById(11))!.kind, DarkroomJobKind.dawn);
    final manual = await db.darkroomJobsDao.getById(12);
    expect(manual!.kind, DarkroomJobKind.manual);
    expect(manual.state, DarkroomJobState.failed);
    expect(manual.progress, 0.4);
  });

  test(
    'the journal rows survive the rebuild and still follow their job',
    () async {
      final db = await upgradeV76();
      Future<int> journalRows() async =>
          (await db
                  .customSelect(
                    'SELECT count(*) AS c FROM delivery_journal WHERE job_id = ?',
                    variables: [Variable<int>(10)],
                  )
                  .getSingle())
              .read<int>('c');
      expect(await journalRows(), 2);
      final violations = await db
          .customSelect('PRAGMA foreign_key_check')
          .get();
      expect(violations, isEmpty);

      await db.darkroomJobsDao.deleteJob(10);
      expect(
        await journalRows(),
        0,
        reason: 'the journal still references the rebuilt table',
      );
    },
  );

  test('a new delivery row is accepted after the upgrade', () async {
    final db = await upgradeV76();
    final id = await db.darkroomJobsDao.enqueue(
      kind: DarkroomJobKind.delivery,
      note: 'Guided master build delivery: M42',
    );
    expect(
      (await db.darkroomJobsDao.getById(id))!.kind,
      DarkroomJobKind.delivery,
    );
  });
}
