// The Darkroom job store in backups: only the master builds and night-end
// runs ride a backup; a backup written before schema 78 still brings its
// builds and runs back from its `darkroom_state` documents; a merge keeps
// this database's builds and runs where it has some; and a restored run that
// had not finished is ended, never carried on.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';

import '../harness/fixture.dart';
import 'backup_restore_support.dart';

final _plans =
    fixture('persisted_values/darkroom_build_plan.json')
        as Map<String, dynamic>;

DarkroomBuildJob _job(String target, DarkroomJobStage stage, int day) =>
    DarkroomBuildJob(
      target: target,
      stage: stage,
      message: stage == DarkroomJobStage.done ? 'Masters ready' : 'Check',
      startedAt: DateTime.utc(2026, 10, day, 4),
      finishedAt: stage == DarkroomJobStage.done
          ? DateTime.utc(2026, 10, day, 5)
          : null,
      plan: DarkroomBuildPlan.fromJson({
        ...(_plans['plan_fresh'] as Map<String, dynamic>),
        'target': target,
      }),
      directory: '/masters/$target',
    );

NightEndRun _run(String id, int day) => NightEndRun(
  id: id,
  sessionId: 7,
  startedAt: DateTime.utc(2026, 10, day, 10),
  finishedAt: DateTime.utc(2026, 10, day, 11),
  reason: 'dawn ended imaging',
  calibrate: const NightEndStep(NightEndStepState.done),
  targets: const [],
);

/// A run the backup caught half-way: built, not yet delivered or announced,
/// with a second target held for the operator at the framing check.
NightEndRun _unfinished(String id) => NightEndRun(
  id: id,
  sessionId: 7,
  startedAt: DateTime.utc(2026, 10, 24, 10),
  reason: 'dawn ended imaging',
  calibrate: const NightEndStep(NightEndStepState.done, 'Took 20 darks.'),
  targets: const [
    NightEndTarget(
      target: 'NGC891',
      build: NightEndStep(NightEndStepState.done, 'Masters ready.'),
      deliver: NightEndStep.pending,
    ),
    NightEndTarget(
      target: 'M31',
      build: NightEndStep(NightEndStepState.waiting, 'Check framing.'),
      deliver: NightEndStep(NightEndStepState.running),
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late LoggingService logger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skotiq_job_backup_');
    logger = testLogger(dir);
  });
  tearDown(() => dir.delete(recursive: true));

  BackupService service(SkotiqDatabase db) => BackupService(
    database: db,
    logger: logger,
    backupDirectoryProvider: () async => Directory('${dir.path}/backups'),
  );

  Future<List<String>> kinds(SkotiqDatabase db) async => [
    for (final row
        in await db
            .customSelect('SELECT kind FROM darkroom_jobs ORDER BY id')
            .get())
      row.read<String>('kind'),
  ];

  test(
    'a merge into the running app shows the merged night-end runs',
    () async {
      final source = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(source.close);
      await DarkroomJobStore(
        source.darkroomJobsDao,
      ).saveNightEndRuns([_run('night-1', 23)]);
      final file = '${dir.path}/runs.skbackup';
      final made = await service(source).createBackup(customPath: file);
      expect(made.success, isTrue, reason: made.errorMessage);

      final running = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(running.close);
      final backups = Provider(
        (ref) => backupServiceFor(
          ref,
          backupDirectory: () async => Directory('${dir.path}/backups'),
        ),
      );
      final app = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(running),
          loggingServiceProvider.overrideWithValue(logger),
        ],
      );
      addTearDown(app.dispose);
      await app.read(nightEndRunnerProvider).start();
      expect(app.read(nightEndRunsProvider), isEmpty);

      final result = await app.read(backups).restoreBackup(filePath: file);
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(app.read(nightEndRunsProvider).map((r) => r.id), ['night-1']);
    },
  );

  test('a backup holds the builds and night-end runs, not the passes or '
      'deliveries', () async {
    final source = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(source.close);
    final pass = await source.darkroomJobsDao.enqueue(
      kind: DarkroomJobKind.manual,
    );
    await source.darkroomJobsDao.markRunning(pass);
    await source.darkroomJobsDao.enqueue(kind: DarkroomJobKind.delivery);
    final store = DarkroomJobStore(source.darkroomJobsDao);
    await store.saveBuilds(
      current: _job('NGC891', DarkroomJobStage.awaitingReview, 23),
      held: const [],
      recent: [_job('M81', DarkroomJobStage.done, 22)],
    );
    await store.saveNightEndRuns([_run('night-1', 23)]);

    final file = '${dir.path}/jobs.skbackup';
    final made = await service(source).createBackup(customPath: file);
    expect(made.success, isTrue, reason: made.errorMessage);
    final head = await readBackupArchiveHeadForTest(file);
    expect(head['darkroom_jobs'], 3);

    final restored = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(restored.close);
    final result = await service(restored).restoreBackup(filePath: file);
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(await kinds(restored), ['build', 'build', 'night_end']);
  });

  test('a backup from before schema 78 brings its builds and runs back from '
      'its darkroom_state documents', () async {
    final archive =
        jsonDecode(
              File(
                'test/fixtures/backups/backup_3_0.skbackup',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final held = _plans['job_awaiting_review'] as Map<String, dynamic>;
    (archive['tables'] as Map)['darkroom_state'] = [
      {
        'key': 'build_jobs.v1',
        'value': jsonEncode({
          'current': null,
          'held': [held],
          'recent': [_job('M81', DarkroomJobStage.done, 22).toJson()],
        }),
        'updated_at': '2026-10-23T06:00:00.000Z',
      },
      {
        'key': 'night_end_runs.v1',
        'value': jsonEncode({
          'runs': [_run('night-1', 23).toJson()],
        }),
        'updated_at': '2026-10-23T06:00:00.000Z',
      },
    ];
    final file = File('${dir.path}/old.skbackup')
      ..writeAsStringSync(jsonEncode(archive));

    final merged = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(merged.close);
    final result = await service(merged).restoreBackup(filePath: file.path);
    expect(result.success, isTrue, reason: result.errorMessage);
    final replaced = await replacedDatabase(dir, file.path, logger);
    addTearDown(replaced.close);

    for (final db in [merged, replaced]) {
      expect(await kinds(db), ['build', 'build', 'night_end']);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await container.read(darkroomBuildJobsProvider.notifier).restore();
      expect(
        container.read(darkroomHeldBuildsProvider).single.toJson(),
        DarkroomBuildJob.fromJson(held).toJson(),
      );
      expect(container.read(darkroomRecentBuildsProvider).single.target, 'M81');
      expect(container.read(darkroomBuildJobsProvider), isNull);
      final runs = await DarkroomJobStore(
        db.darkroomJobsDao,
      ).readNightEndRuns();
      expect(runs.single['id'], 'night-1');
    }
  });

  test(
    'a run the backup caught unfinished comes back ended, on a merge, a '
    'replace and from a backup older than schema 78; a build caught '
    'building comes back stopped; this database\'s own run is left alone',
    () async {
      final source = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(source.close);
      final backedUp = DarkroomJobStore(source.darkroomJobsDao);
      await backedUp.saveNightEndRuns([
        _unfinished('night-cut'),
        _run('n1', 22),
      ]);
      await backedUp.saveBuilds(
        current: _job('NGC891', DarkroomJobStage.building, 24),
        held: const [],
        recent: const [],
      );
      final file = '${dir.path}/cut.skbackup';
      expect(
        (await service(source).createBackup(customPath: file)).success,
        isTrue,
      );

      final merged = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(merged.close);
      expect(
        (await service(merged).restoreBackup(filePath: file)).success,
        isTrue,
      );
      await _endsTheRestoredRun(merged, 'merge');
      final replaced = await replacedDatabase(dir, file, logger);
      addTearDown(replaced.close);
      await _endsTheRestoredRun(replaced, 'replace');

      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(merged)],
      );
      addTearDown(container.dispose);
      await container.read(darkroomBuildJobsProvider.notifier).restore();
      expect(
        container.read(darkroomBuildJobsProvider)!.stage,
        DarkroomJobStage.stopped,
      );

      final archive =
          jsonDecode(
                File(
                  'test/fixtures/backups/backup_3_0.skbackup',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      (archive['tables'] as Map)['darkroom_state'] = [
        {
          'key': 'night_end_runs.v1',
          'value': jsonEncode({
            'runs': [_unfinished('night-cut').toJson()],
          }),
          'updated_at': '2026-10-24T11:00:00.000Z',
        },
      ];
      final old = File('${dir.path}/old.skbackup')
        ..writeAsStringSync(jsonEncode(archive));
      final fromOld = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(fromOld.close);
      expect(
        (await service(fromOld).restoreBackup(filePath: old.path)).success,
        isTrue,
      );
      await _endsTheRestoredRun(fromOld, 'a backup older than schema 78');

      final live = SkotiqDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      final mine = DarkroomJobStore(live.darkroomJobsDao);
      await mine.saveNightEndRuns([_unfinished('night-live')]);
      expect(
        (await service(live).restoreBackup(filePath: file)).success,
        isTrue,
      );
      final own = [
        for (final r in await mine.readNightEndRuns()) NightEndRun.fromJson(r),
      ];
      expect(own.single.id, 'night-live');
      expect(
        own.single.finished,
        isFalse,
        reason: 'this database\'s own run still carries on',
      );
    },
  );

  test('a merge keeps the builds this database has and adds the runs it does '
      'not', () async {
    final source = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(source.close);
    final backedUp = DarkroomJobStore(source.darkroomJobsDao);
    await backedUp.saveBuilds(
      current: _job('M81', DarkroomJobStage.done, 22),
      held: const [],
      recent: const [],
    );
    await backedUp.saveNightEndRuns([_run('night-1', 22)]);
    final file = '${dir.path}/jobs.skbackup';
    expect(
      (await service(source).createBackup(customPath: file)).success,
      isTrue,
    );

    final live = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    final mine = DarkroomJobStore(live.darkroomJobsDao);
    await mine.saveBuilds(
      current: _job('NGC891', DarkroomJobStage.awaitingReview, 24),
      held: const [],
      recent: const [],
    );
    final result = await service(live).restoreBackup(filePath: file);
    expect(result.success, isTrue, reason: result.errorMessage);

    final builds = await mine.readBuilds();
    expect(builds.single.job['target'], 'NGC891');
    expect((await mine.readNightEndRuns()).single['id'], 'night-1');
  });

  test('a backup from 9.6 or older brings a canceled build and the safety '
      'acknowledgment back in their schema 80 spelling', () async {
    final archive =
        jsonDecode(
              File(
                'test/fixtures/backups/backup_3_0.skbackup',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    // As 9.6.0 wrote them: a stopped build's row reads `cancelled`, and the
    // acknowledgment sits under its old key.
    (archive['tables'] as Map)['darkroom_jobs'] = [
      {
        'id': 1,
        'session_id': null,
        'kind': 'build',
        'state': 'cancelled',
        'progress': 0.0,
        'note': null,
        'error_text': null,
        'attempts': 0,
        'created_at': 1761184800,
        'started_at': 1761184800,
        'finished_at': 1761188400,
        'payload_json': jsonEncode(
          _job('M42', DarkroomJobStage.stopped, 23).toJson(),
        ),
      },
    ];
    const ack = '{"reason":"clouds passing","durationMinutes":30}';
    (archive['settings'] as Map)['safety_last_acknowledgement'] = ack;
    final file = File('${dir.path}/v9_6.skbackup')
      ..writeAsStringSync(jsonEncode(archive));

    final merged = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(merged.close);
    final result = await service(merged).restoreBackup(filePath: file.path);
    expect(result.success, isTrue, reason: result.errorMessage);
    final replaced = await replacedDatabase(dir, file.path, logger);
    addTearDown(replaced.close);

    for (final db in [merged, replaced]) {
      final states = [
        for (final row
            in await db
                .customSelect(
                  "SELECT state FROM darkroom_jobs WHERE kind = 'build'",
                )
                .get())
          row.read<String>('state'),
      ];
      expect(states, ['canceled']);
    }
    expect(
      await replaced.settingsDao.getSetting('safety_last_acknowledgment'),
      ack,
    );
    expect(
      await replaced.settingsDao.getSetting('safety_last_acknowledgement'),
      isNull,
    );
  });
}

Future<void> _endsTheRestoredRun(SkotiqDatabase db, String reason) async {
  final runs = [
    for (final r in await DarkroomJobStore(
      db.darkroomJobsDao,
    ).readNightEndRuns())
      NightEndRun.fromJson(r),
  ];
  final run = runs.singleWhere((r) => r.id == 'night-cut');
  expect(run.finished, isTrue, reason: reason);
  expect(run.calibrate.detail, 'Took 20 darks.');
  final ngc = run.targets.firstWhere((t) => t.target == 'NGC891');
  expect(ngc.build.state, NightEndStepState.done);
  expect(ngc.deliver.state, NightEndStepState.skipped, reason: reason);
  expect(ngc.deliver.detail, restoredNightEndStepNote);
  final m31 = run.targets.firstWhere((t) => t.target == 'M31');
  expect(
    m31.build.state,
    NightEndStepState.waiting,
    reason: 'a hold waits for the operator, who may still resume it',
  );
  expect(m31.deliver.state, NightEndStepState.skipped);
  expect(run.message.state, NightEndStepState.skipped);
  final row = await db
      .customSelect(
        "SELECT state, finished_at FROM darkroom_jobs WHERE kind = 'night_end' "
        "AND json_extract(payload_json, '\$.id') = 'night-cut'",
      )
      .getSingle();
  expect(row.read<String>('state'), 'done', reason: reason);
  expect(row.read<int?>('finished_at'), isNotNull, reason: reason);
}

/// The `tableCounts` the backup at [path] states in its head.
Future<Map<String, Object?>> readBackupArchiveHeadForTest(String path) async {
  final line = File(path).readAsLinesSync().first;
  final head = jsonDecode('${line.substring(0, line.length - 1)}}') as Map;
  return Map<String, Object?>.from(
    (head['metadata'] as Map)['tableCounts'] as Map,
  );
}
