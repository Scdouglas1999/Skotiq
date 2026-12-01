// Schema 78: the master builds (`build_jobs.v1`) and night-end runs
// (`night_end_runs.v1`) move out of the `darkroom_state` documents into
// `darkroom_jobs` rows of their own, and `darkroom_state` is dropped. The
// table is rebuilt for its new column and CHECK, so the passes, deliveries
// and delivery journal under it must survive.
//
// The documents below are written as the base build wrote them (literal JSON,
// not today's models). What the app reads back after the upgrade is held to
// what the base build's restore made of the same documents: each entry read
// with the same decoder, an unreadable one left out, a build that was running
// coming back stopped. The plans and the waiting build are the ones the 9.5
// writers saved (test_fixtures/persisted_values/darkroom_build_plan.json).
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/database.dart';

import '../harness/fixture.dart';
import 'generated_schemas/schema.dart';

final _fixtures =
    fixture('persisted_values/darkroom_build_plan.json')
        as Map<String, dynamic>;

Map<String, Object?> _build(
  String target,
  String stage, {
  required String startedAt,
  String? finishedAt,
  String message = 'Masters ready',
  String? error,
}) => {
  'target': target,
  'stage': stage,
  'message': message,
  'startedAt': startedAt,
  'finishedAt': ?finishedAt,
  'unattended': true,
  'nightRunId': 'night-7-1',
  'plan': {..._fixtures['plan_fresh'] as Map, 'target': target},
  'directory': '/masters/$target',
  'filterResults': [
    {'filter': 'L', 'frameCount': 2, 'totalIntegrationSec': 240},
  ],
  'error': ?error,
  'warnings': ['One light was left out: cloud.'],
  'overallTotal': 2,
};

Map<String, Object?> _run(String id, {String? finishedAt}) => {
  'id': id,
  'sessionId': 7,
  'startedAt': '2026-10-23T10:00:00.000Z',
  'finishedAt': ?finishedAt,
  'reason': 'dawn ended imaging',
  'calibrate': {'state': 'done', 'detail': 'Took 20 darks.'},
  'targets': [
    {
      'target': 'NGC891',
      'build': {'state': finishedAt == null ? 'running' : 'done'},
      'deliver': {'state': 'pending'},
      'nights': 3,
      'directory': '/masters/NGC891',
      'waitingForCalibration': false,
    },
  ],
  'message': {'state': 'pending'},
};

final _active = _build(
  'M31',
  'building',
  startedAt: '2026-10-24T03:00:00.000Z',
  message: 'Building L',
);
final _held = _fixtures['job_awaiting_review'] as Map<String, dynamic>;
final _recent = [
  for (var i = 0; i < 20; i++)
    _build(
      'Target $i',
      i.isEven ? 'done' : (i % 3 == 0 ? 'failed' : 'stopped'),
      startedAt: DateTime.utc(2026, 10, 1 + i, 4).toIso8601String(),
      finishedAt: DateTime.utc(2026, 10, 1 + i, 5).toIso8601String(),
      error: i % 3 == 0 && i.isOdd ? 'The native build failed.' : null,
    ),
];

final _buildJobs = {
  'current': _active,
  'held': [_held],
  'recent': [
    ..._recent,
    // Neither could be read back by the base build.
    {'stage': 'done', 'startedAt': '2026-10-01T00:00:00.000Z'},
    _build('Old', 'queued', startedAt: '2026-09-01T00:00:00.000Z'),
  ],
};

final _runs = {
  'runs': [
    _run('night-7-2'),
    _run('night-7-1', finishedAt: '2026-10-23T11:00:00.000Z'),
  ],
};

DarkroomBuildJob? _baseDecode(Object? json) {
  try {
    return DarkroomBuildJob.fromJson(
      jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
    );
  } catch (_) {
    return null;
  }
}

List<Object?> _asJson(Iterable<DarkroomBuildJob> jobs) =>
    jsonDecode(jsonEncode([for (final j in jobs) j.toJson()])) as List;

void main() {
  final verifier = SchemaVerifier(GeneratedHelper());

  Future<SkotiqDatabase> upgradeV77({
    Map<String, Object?> documents = const {},
  }) async {
    final schema = await verifier.schemaAt(77);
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
    raw.execute(insertJob, [10, null, 'delivery', 'done', 1.0, 'M31', 1, 2000]);
    raw.execute(insertJob, [11, 7, 'dawn', 'queued', 0.0, null, 0, 2001]);
    raw.execute(
      'INSERT INTO delivery_journal '
      '(target_id, job_id, file_path, bytes, state, attempts, created_at, '
      "updated_at) VALUES (1, 10, 'm31_L.fits', 100, 'retrying', 1, 3000, "
      '3000)',
    );
    for (final MapEntry(:key, :value) in documents.entries) {
      raw.execute(
        'INSERT INTO darkroom_state ("key", value, updated_at) '
        'VALUES (?, ?, ?)',
        [key, value is String ? value : jsonEncode(value), '2026-10-24'],
      );
    }
    final db = SkotiqDatabase.forTesting(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
    return db;
  }

  test('the builds come back as the base build read them', () async {
    final db = await upgradeV77(documents: {'build_jobs.v1': _buildJobs});
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await container.read(darkroomBuildJobsProvider.notifier).restore();

    expect(
      _asJson(container.read(darkroomHeldBuildsProvider)),
      _asJson([_baseDecode(_held)!]),
    );
    final recent = [
      for (final r in _buildJobs['recent']! as List)
        if (_baseDecode(r) case final job?) job,
    ];
    expect(recent, hasLength(20));
    expect(
      _asJson(container.read(darkroomRecentBuildsProvider)),
      _asJson(recent),
    );
    final current = container.read(darkroomBuildJobsProvider)!;
    final saved = _baseDecode(_active)!;
    expect(current.stage, DarkroomJobStage.stopped);
    expect(current.message, contains('before the build started'));
    expect(
      {...current.toJson()}
        ..remove('stage')
        ..remove('message')
        ..remove('finishedAt'),
      {...saved.toJson()}
        ..remove('stage')
        ..remove('message')
        ..remove('finishedAt'),
    );
  });

  test('each build row states the job its payload holds', () async {
    final db = await upgradeV77(documents: {'build_jobs.v1': _buildJobs});
    final rows = await db
        .customSelect(
          'SELECT state, note, error_text, created_at, finished_at, '
          "payload_json FROM darkroom_jobs WHERE kind = 'build' ORDER BY id",
        )
        .get();
    expect(rows, hasLength(22));
    for (final row in rows) {
      final payload = jsonDecode(row.read<String>('payload_json')) as Map;
      final job = DarkroomBuildJob.fromJson(
        Map<String, dynamic>.from(payload['job'] as Map),
      );
      expect(row.read<String>('state'), darkroomJobStateOf(job.stage).wire);
      expect(row.read<String?>('note'), job.message);
      expect(row.read<String?>('error_text'), job.error);
      expect(
        row.read<int>('created_at'),
        job.startedAt.toUtc().millisecondsSinceEpoch ~/ 1000,
      );
    }
    expect(
      [
        for (final row in rows)
          (jsonDecode(row.read<String>('payload_json')) as Map)['place'],
      ],
      ['current', 'held', for (var i = 0; i < 20; i++) 'recent'],
    );
  });

  test('the night-end runs come back in their order, the unfinished one '
      'still owed', () async {
    final db = await upgradeV77(documents: {'night_end_runs.v1': _runs});
    final runs = [
      for (final r in await DarkroomJobStore(
        db.darkroomJobsDao,
      ).readNightEndRuns())
        NightEndRun.fromJson(r),
    ];
    expect(
      jsonDecode(jsonEncode([for (final r in runs) r.toJson()])),
      jsonDecode(
        jsonEncode([
          for (final r in _runs['runs']!)
            NightEndRun.fromJson(Map<String, dynamic>.from(r)).toJson(),
        ]),
      ),
    );
    final states = await db
        .customSelect(
          "SELECT state FROM darkroom_jobs WHERE kind = 'night_end' "
          'ORDER BY id',
        )
        .get();
    expect(
      [for (final s in states) s.read<String>('state')],
      ['running', 'done'],
    );
  });

  test('darkroom_state is gone; a key nothing read makes no row and an '
      'unreadable document makes none', () async {
    final db = await upgradeV77(
      documents: {
        'master_builds': {
          'jobs': [1, 2],
        },
        'night_end_runs.v1': 'not json',
      },
    );
    expect(
      await db
          .customSelect(
            "SELECT 1 FROM sqlite_master WHERE name = 'darkroom_state'",
          )
          .get(),
      isEmpty,
    );
    expect(
      await db
          .customSelect(
            "SELECT 1 FROM darkroom_jobs WHERE kind IN ('build', 'night_end')",
          )
          .get(),
      isEmpty,
    );
  });

  test(
    'the passes, deliveries and their journal survive the rebuild',
    () async {
      final db = await upgradeV77(documents: {'build_jobs.v1': _buildJobs});
      final delivery = await db.darkroomJobsDao.getById(10);
      expect(delivery!.kind, DarkroomJobKind.delivery);
      expect(delivery.state, DarkroomJobState.done);
      final pass = await db.darkroomJobsDao.getById(11);
      expect(pass!.kind, DarkroomJobKind.dawn);
      expect(pass.state, DarkroomJobState.queued);
      expect(await db.darkroomJobsDao.nextQueued(), isNotNull);
      expect((await db.darkroomJobsDao.nextQueued())!.id, 11);
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      await db.darkroomJobsDao.deleteJob(10);
      expect(
        (await db
                .customSelect(
                  'SELECT count(*) AS c FROM delivery_journal WHERE job_id = ?',
                  variables: const [Variable<int>(10)],
                )
                .getSingle())
            .read<int>('c'),
        0,
      );
    },
  );
}
