// Schema 80: stored names are spelled in American English. The safety
// acknowledgment setting is renamed and a canceled Darkroom job's state reads
// `canceled`. The rows below are written into the 9.6.0 schema (79) as the
// 9.6.0 build wrote them; every value must survive the upgrade, and a job the
// upgrade carries must read back as the job it was.
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/src/database/database.dart';

import 'generated_schemas/schema.dart';

const _ack =
    '{"reason":"clouds passing","durationMinutes":30,'
    '"acknowledgedAt":"2026-12-01T03:00:00.000Z"}';

/// darkroom_jobs rows as 9.6.0 stored them: (kind, state, note, error, payload).
const _jobs = [
  ('dawn', 'cancelled', 'stopped at dawn', 'Canceled by the operator', null),
  ('build', 'cancelled', null, null, '{"target":"M31","stage":"stopped"}'),
  ('manual', 'done', 'all done', null, null),
  ('delivery', 'failed', null, 'disk full', null),
  ('night_end', 'queued', null, null, '{"id":"night-7-1"}'),
];

/// The rows schema [version]'s kind CHECK allows.
List<(String, String, String?, String?, String?)> _jobsAt(int version) => [
  for (final job in _jobs)
    if (version >= 78 || job.$1 == 'dawn' || job.$1 == 'manual') job,
];

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  Future<SkotiqDatabase> upgradeFrom(int version) async {
    final schema = await verifier.schemaAt(version);
    final raw = schema.rawDatabase;
    raw.execute('INSERT INTO app_settings (key, value) VALUES (?, ?), (?, ?)', [
      'safety_last_acknowledgement',
      _ack,
      'dither_ra_only',
      'true',
    ]);
    var created = 1764550000;
    for (final (kind, state, note, error, payload) in _jobsAt(version)) {
      raw.execute(
        'INSERT INTO darkroom_jobs (kind, state, progress, note, error_text, '
        'attempts, created_at${version >= 78 ? ', payload_json' : ''}) '
        'VALUES (?, ?, 0.5, ?, ?, 1, ?${version >= 78 ? ', ?' : ''})',
        [kind, state, note, error, created++, if (version >= 78) payload],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db;
  }

  Future<String?> setting(SkotiqDatabase db, String key) async =>
      (await db
              .customSelect(
                'SELECT value FROM app_settings WHERE key = ?',
                variables: [Variable.withString(key)],
              )
              .getSingleOrNull())
          ?.read<String>('value');

  Future<List<Map<String, Object?>>> jobRows(SkotiqDatabase db) async => [
    for (final row
        in await db
            .customSelect(
              'SELECT kind, state, progress, note, error_text, attempts, '
              'created_at FROM darkroom_jobs ORDER BY created_at',
            )
            .get())
      row.data,
  ];

  for (final version in [79, 78, 77]) {
    group('from schema $version', () {
      test('the safety acknowledgment carries to its new key', () async {
        final db = await upgradeFrom(version);
        expect(await setting(db, 'safety_last_acknowledgment'), _ack);
        expect(await setting(db, 'safety_last_acknowledgement'), isNull);
        expect(await setting(db, 'dither_ra_only'), 'true');
      });

      test(
        'every Darkroom job keeps its values, a canceled one its state',
        () async {
          final db = await upgradeFrom(version);
          final rows = await jobRows(db);
          final jobs = _jobsAt(version);
          expect(rows, hasLength(jobs.length));
          for (var i = 0; i < jobs.length; i++) {
            final (kind, state, note, error, _) = jobs[i];
            expect(rows[i], {
              'kind': kind,
              'state': state == 'cancelled' ? 'canceled' : state,
              'progress': 0.5,
              'note': note,
              'error_text': error,
              'attempts': 1,
              'created_at': 1764550000 + i,
            });
          }
          final canceled = await db.darkroomJobsDao.listByState(
            DarkroomJobState.canceled,
          );
          expect(canceled, hasLength(version >= 78 ? 2 : 1));
        },
      );
    });
  }

  test('a job canceled after the upgrade is stored as canceled', () async {
    final db = await upgradeFrom(79);
    final queued = (await db.darkroomJobsDao.listByState(
      DarkroomJobState.queued,
    )).single;
    await db.darkroomJobsDao.markCanceled(queued.id!);
    final rows = await jobRows(db);
    expect(rows.where((r) => r['state'] == 'canceled'), hasLength(3));
  });

  test('a fresh database has the new spellings only', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final sql =
        (await db
                .customSelect(
                  "SELECT sql FROM sqlite_master WHERE name = 'darkroom_jobs'",
                )
                .getSingle())
            .read<String>('sql');
    expect(sql, contains("'canceled'"));
    expect(sql, isNot(contains('cancelled')));
  });
}
