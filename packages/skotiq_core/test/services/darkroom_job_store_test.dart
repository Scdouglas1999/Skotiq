// The master builds and night-end runs are rows of the Darkroom job store:
// saved whole by their owners, read back in their order, never moved by the
// queue's transitions, never taken by the pass queue, and left to their owners
// by the start-up crash recovery.
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/legacy_darkroom_state.dart';

DarkroomBuildJob _job(String target, DarkroomJobStage stage) =>
    DarkroomBuildJob(
      target: target,
      stage: stage,
      message: 'Stage ${stage.name}',
      startedAt: DateTime.utc(2026, 10, 23, 4),
      finishedAt: switch (stage) {
        DarkroomJobStage.done ||
        DarkroomJobStage.failed ||
        DarkroomJobStage.stopped => DateTime.utc(2026, 10, 23, 5),
        _ => null,
      },
      error: stage == DarkroomJobStage.failed ? 'It failed.' : null,
    );

NightEndRun _run(String id, {bool finished = true}) => NightEndRun(
  id: id,
  sessionId: 7,
  startedAt: DateTime.utc(2026, 10, 23, 10),
  finishedAt: finished ? DateTime.utc(2026, 10, 23, 11) : null,
  reason: 'dawn ended imaging',
  calibrate: const NightEndStep(NightEndStepState.done),
  targets: const [],
);

void main() {
  late SkotiqDatabase db;
  late DarkroomJobStore store;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    store = DarkroomJobStore(db.darkroomJobsDao);
  });
  tearDown(() => db.close());

  Future<List<Map<String, Object?>>> rows(String kind) async => [
    for (final row
        in await db
            .customSelect(
              'SELECT state, note, error_text, finished_at FROM darkroom_jobs '
              'WHERE kind = ? ORDER BY id',
              variables: [Variable.withString(kind)],
            )
            .get())
      row.data,
  ];

  test('every build stage has a row state, the same one the schema-78 '
      'upgrade gives a saved build at that stage', () async {
    for (final stage in DarkroomJobStage.values) {
      await store.saveBuilds(
        current: _job('M31', stage),
        held: const [],
        recent: const [],
      );
      final saved = (await rows('build')).single;
      expect(saved['state'], darkroomJobStateOf(stage).wire, reason: '$stage');
      final moved = darkroomJobRowsOfLegacyState(
        'build_jobs.v1',
        jsonEncode({'current': _job('M31', stage).toJson()}),
      ).single;
      expect(moved.state, saved['state'], reason: '$stage');
      expect(saved['note'], 'Stage ${stage.name}');
      expect(saved['error_text'], moved.errorText);
    }
  });

  test(
    'the builds read back in the order and places they were saved',
    () async {
      await store.saveBuilds(
        current: _job('NGC891', DarkroomJobStage.awaitingReview),
        held: [_job('M81', DarkroomJobStage.awaitingReview)],
        recent: [
          _job('M31', DarkroomJobStage.done),
          _job('M33', DarkroomJobStage.failed),
        ],
      );
      final saved = await store.readBuilds();
      expect(
        [for (final s in saved) (s.place, s.job['target'])],
        [
          (DarkroomBuildPlace.current, 'NGC891'),
          (DarkroomBuildPlace.held, 'M81'),
          (DarkroomBuildPlace.recent, 'M31'),
          (DarkroomBuildPlace.recent, 'M33'),
        ],
      );
      expect(
        saved.last.job,
        jsonDecode(jsonEncode(_job('M33', DarkroomJobStage.failed).toJson())),
      );

      await store.saveBuilds(current: null, held: const [], recent: const []);
      expect(await store.readBuilds(), isEmpty);
    },
  );

  test(
    'the runs read back in their order; an unfinished one is running',
    () async {
      await store.saveNightEndRuns([
        _run('night-2', finished: false),
        _run('night-1'),
      ]);
      expect(
        [for (final r in await store.readNightEndRuns()) r['id']],
        ['night-2', 'night-1'],
      );
      expect(
        [for (final r in await rows('night_end')) r['state']],
        ['running', 'done'],
      );
    },
  );

  test('saving builds or runs leaves the passes, deliveries and the other '
      'kind alone', () async {
    final dao = db.darkroomJobsDao;
    final pass = await dao.enqueue(kind: DarkroomJobKind.dawn);
    final delivery = await dao.enqueue(kind: DarkroomJobKind.delivery);
    await store.saveNightEndRuns([_run('night-1')]);
    await store.saveBuilds(
      current: _job('M31', DarkroomJobStage.done),
      held: const [],
      recent: const [],
    );
    await store.saveBuilds(current: null, held: const [], recent: const []);
    expect((await dao.getById(pass))!.state, DarkroomJobState.queued);
    expect((await dao.getById(delivery))!.kind, DarkroomJobKind.delivery);
    expect(await store.readNightEndRuns(), hasLength(1));
  });

  test('a build or a run is never queued, and the pass queue never offers a '
      'build waiting at the framing check', () async {
    final dao = db.darkroomJobsDao;
    expect(() => dao.enqueue(kind: DarkroomJobKind.build), throwsArgumentError);
    expect(
      () => dao.enqueue(kind: DarkroomJobKind.nightEnd),
      throwsArgumentError,
    );
    expect(() => dao.documentsOf(DarkroomJobKind.dawn), throwsArgumentError);
    await store.saveBuilds(
      current: _job('M31', DarkroomJobStage.awaitingReview),
      held: const [],
      recent: const [],
    );
    expect(await dao.nextQueued(), isNull);
    final pass = await dao.enqueue();
    expect((await dao.nextQueued())!.id, pass);
  });

  test(
    'the start-up crash recovery leaves builds and runs to their owners',
    () async {
      await store.saveBuilds(
        current: _job('M31', DarkroomJobStage.building),
        held: [_job('M81', DarkroomJobStage.awaitingReview)],
        recent: const [],
      );
      await store.saveNightEndRuns([_run('night-2', finished: false)]);
      final before = [...await rows('build'), ...await rows('night_end')];

      await recoverFromPreviousProcessExit(db);

      expect([...await rows('build'), ...await rows('night_end')], before);
      expect(
        [for (final s in await store.readBuilds()) s.job['target']],
        ['M31', 'M81'],
      );
    },
  );
}
