// The whole night-end chain, from the dawn park to the morning message, over
// a target imaged on several nights: calibration, the multi-night build, the
// fold of a new night into it, delivery, the message and its deep link, and
// the run and the builds coming back after a restart.

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_app/router/app_routes.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show SequencerNightEnd, SequencerTriggerAction;
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import 'night_end_fakes.dart';

void main() {
  late SkotiqDatabase db;
  late Directory folder;
  late Directory drop;
  late FakeBuildNative native;
  late RecordingNotifications notifications;
  late InstantCalibration calibration;
  late int target;
  var run = 10;
  var generation = 0;

  ProviderContainer launch() {
    final container = ProviderContainer(
      overrides: nightEndOverrides(
        db: db,
        native: native,
        notifications: notifications,
        calibration: calibration,
        outputRoot: folder,
      ),
    );
    addTearDown(container.dispose);
    container.read(nightEndCoordinatorProvider);
    return container;
  }

  /// One night of [filters], two 120 s subs each, in its own session. The
  /// subs of the night that is ending carry its run id.
  Future<int> night(
    DateTime evening,
    List<String> filters, {
    int? runId,
  }) async {
    final session = await db.into(db.imagingSessions).insert(
          ImagingSessionsCompanion.insert(startTime: evening),
        );
    for (final filter in filters) {
      for (var i = 0; i < 2; i++) {
        final at = evening.add(Duration(hours: 2, minutes: 10 * i));
        final name = '${filter}_${evening.day}_$i.fits';
        await File('${folder.path}/$name').writeAsString('raw');
        final id = await db.imagesDao.createImage(
          CapturedImagesCompanion.insert(
            targetId: Value(target),
            sessionId: Value(session),
            filePath: '${folder.path}/$name',
            fileName: name,
            exposureDuration: 120,
            filter: Value(filter),
            sensorTemp: const Value(-10),
            capturedAt: at,
          ),
        );
        if (runId != null) {
          await db.imagesDao.stampProducingNode(
            imageId: id,
            producingNodeId: 'expose',
            producingRunId: '$runId',
          );
        }
      }
    }
    return session;
  }

  /// The dawn park ends the run of [session], as the dawn trigger's stop
  /// reaches the app.
  void dawnEnds(ProviderContainer container, int session, int runId) {
    container
        .read(runRecordProvider.notifier)
        .setStopEvidence(sequenceStopTriggerDecision(
          triggerId: 'dawn_approaching',
          triggerName: 'Dawn Approaching',
          action: SequencerTriggerAction.parkAndAbort,
          nightEnd: SequencerNightEnd.dawn,
        ));
    container
        .read(runRecordProvider.notifier)
        .publishTerminal(SequenceTerminalRunResult(
          generation: ++generation,
          outcome: SequenceExecutionState.idle,
          runStatus: SequenceRunStatus.aborted,
          runId: runId,
          dbSessionId: session,
        ));
  }

  /// The newest of [count] night-end runs, once [container] has handled
  /// every night handed to it.
  Future<NightEndRun> nightEndRun(
      ProviderContainer container, int count) async {
    await container.read(nightEndCoordinatorProvider).idle();
    final runs = container.read(nightEndRunsProvider);
    expect(runs, hasLength(count));
    expect(runs.first.finished, isTrue);
    return runs.first;
  }

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    folder = await Directory.systemTemp.createTemp('skotiq-night-end-');
    drop = await Directory('${folder.path}/nas').create();
    native = FakeBuildNative();
    notifications = RecordingNotifications();
    calibration = InstantCalibration();
    await db.settingsDao.setSetting(
        NightEndAutomationSettings.allowIncompleteCalibrationKey, 'true');
    target = await db.targetsDao.createTarget(
      TargetsCompanion.insert(name: 'NGC891', ra: 2.4, dec: 42.3),
    );
    await DeliveryTargetsDao(db).create(
      name: 'nas',
      kind: ArtifactDestinationKind.watchedFolder,
      configJson: jsonEncode({'path': drop.path}),
      content: const {
        ArtifactContent.linearMasters,
        ArtifactContent.draftRender,
        ArtifactContent.nightReport,
      },
    );
    await db.settingsDao
        .setSetting(NightEndAutomationSettings.buildKey, 'true');
  });

  tearDown(() async {
    await db.close();
    await folder.delete(recursive: true);
  });

  test('missing calibration holds durably; explicit opt-in can resume',
      () async {
    await db.settingsDao.setSetting(
        NightEndAutomationSettings.allowIncompleteCalibrationKey, 'false');
    final session = await night(DateTime(2026, 10, 27, 20), ['Ha']);
    final app = launch();
    await app
        .read(nightEndRunnerProvider)
        .nightEnded(sessionId: session, reason: 'plan completed');
    final held = app.read(nightEndRunsProvider).single;
    expect(held.targets.single.waitingForCalibration, isTrue);
    expect(held.targets.single.build.state, NightEndStepState.waiting);
    expect(native.built, isEmpty);
    expect(notifications.sent.single.title, contains('calibration'));
    expect(notifications.sent.single.deepLink, kDarkroomActivityPayloadType);
    await app.read(nightEndRunnerProvider).idle();
    final later = launch();
    await later.read(nightEndRunnerProvider).start();
    expect(
        later
            .read(nightEndRunsProvider)
            .single
            .targets
            .single
            .waitingForCalibration,
        isTrue);
    await db.settingsDao.setSetting(
        NightEndAutomationSettings.allowIncompleteCalibrationKey, 'true');
    await later.read(nightEndRunnerProvider).retryCalibration(held.id);
    expect(later.read(nightEndRunsProvider).single.targets.single.build.state,
        NightEndStepState.done);
    expect(
        later
            .read(nightEndRunsProvider)
            .single
            .targets
            .single
            .waitingForCalibration,
        isFalse);
    expect(native.built, ['Ha']);
  });

  test(
      'a night held for calibration is settled by a later build by hand, '
      'also across a restart', () async {
    await db.settingsDao.setSetting(
        NightEndAutomationSettings.allowIncompleteCalibrationKey, 'false');
    final session = await night(DateTime(2026, 10, 27, 20), ['Ha']);
    final app = launch();
    await app
        .read(nightEndRunnerProvider)
        .nightEnded(sessionId: session, reason: 'plan completed');
    final held = app.read(nightEndRunsProvider).single;
    expect(held.targets.single.waitingForCalibration, isTrue);
    await app.read(nightEndRunnerProvider).idle();

    final builtAt = DateTime.now().add(const Duration(minutes: 5));
    await DarkroomJobStore(db.darkroomJobsDao).saveBuilds(
      current: DarkroomBuildJob(
        target: 'NGC891',
        stage: DarkroomJobStage.done,
        message: 'Masters ready',
        startedAt: builtAt.subtract(const Duration(minutes: 2)),
        finishedAt: builtAt,
        directory: '${folder.path}/by-hand',
      ),
      held: const [],
      recent: const [],
    );
    final later = launch();
    await later.read(nightEndRunnerProvider).start();
    await later.read(nightEndRunnerProvider).idle();

    final target = later.read(nightEndRunsProvider).single.targets.single;
    expect(target.waitingForCalibration, isFalse);
    expect(target.build.state, NightEndStepState.done);
    expect(target.build.detail,
        'Built by hand at ${ClockFormat.hm(builtAt.toLocal())}.');
    expect(native.built, isEmpty);
  });

  test('a later build of the held target settles the hold as it finishes',
      () async {
    await db.settingsDao.setSetting(
        NightEndAutomationSettings.allowIncompleteCalibrationKey, 'false');
    final session = await night(DateTime(2026, 10, 27, 20), ['Ha']);
    final app = launch();
    final runner = app.read(nightEndRunnerProvider);
    await runner.nightEnded(sessionId: session, reason: 'plan completed');
    await runner.idle();
    expect(
        app
            .read(nightEndRunsProvider)
            .single
            .targets
            .single
            .waitingForCalibration,
        isTrue);

    await app.read(darkroomBuildJobsProvider.notifier).startUnattended(
          'NGC891',
          announce: false,
          requireCalibration: false,
        );
    await runner.idle();

    final target = app.read(nightEndRunsProvider).single.targets.single;
    expect(target.waitingForCalibration, isFalse);
    expect(target.build.state, NightEndStepState.done);
    expect(target.build.detail, startsWith('Built at '));
    expect(native.built, ['Ha']);
  });

  test(
      'a dawn end calibrates, builds the target from all its nights, '
      'delivers, and sends one morning message that opens the target; the '
      'next night folds in and only its filter is rebuilt', () async {
    await night(DateTime(2026, 10, 21, 20), ['L', 'R']);
    await night(DateTime(2026, 10, 22, 20), ['L', 'R']);
    final tonight = await night(
      DateTime(2026, 10, 23, 20),
      ['L', 'R'],
      runId: ++run,
    );
    final app = launch();
    dawnEnds(app, tonight, run);

    final first = await nightEndRun(app, 1);
    expect(calibration.reasons, ['dawn ended imaging']);
    expect(first.reason, 'dawn ended imaging');
    expect(first.calibrate.state, NightEndStepState.done);
    expect(first.calibrate.detail, contains('20 darks'));
    final ngc = first.targets.single;
    expect(ngc.target, 'NGC891');
    expect(ngc.nights, 3);
    expect(ngc.build.state, NightEndStepState.done);
    expect(ngc.build.detail, contains('3 nights, 12 subs used'));
    expect(ngc.deliver.state, NightEndStepState.done);
    expect(ngc.deliver.detail, startsWith('Delivered'));
    expect(first.message.state, NightEndStepState.done);
    expect(ngc.directory, p.join(folder.path, 'Masters', 'NGC891'));

    expect(native.built, ['L', 'R']);
    for (final build in native.requests.where((r) => r['op'] == 'build')) {
      final lights = [
        for (final g in build['groups'] as List) ...g['lights'] as List,
      ];
      expect(lights, hasLength(6), reason: 'every night of ${build['filter']}');
    }
    expect(drop.listSync(recursive: true).whereType<File>(), isNotEmpty);

    expect(notifications.sent, hasLength(1),
        reason: 'one morning message for the night, nothing per step');
    final message = notifications.sent.single;
    expect(message.title, 'Masters ready: NGC891');
    expect(message.message, contains('3 nights'));
    expect(message.message, contains('Delivered'));
    expect(message.deepLink, 'darkroom_target:NGC891');
    expect(
      AppRoutes.locationOf(darkroomDestinationForPayload(message.deepLink!)!),
      '/darkroom?tab=targets&target=NGC891',
    );
    expect(
      app.read(nightEndCompletionProvider)!.toast.message,
      'NGC891: masters ready from 3 nights.',
    );

    // The next night images L only: it folds into the same build.
    final next = await night(
      DateTime(2026, 10, 24, 20),
      ['L'],
      runId: ++run,
    );
    native.requests.clear();
    dawnEnds(app, next, run);
    final second = await nightEndRun(app, 2);
    expect(native.built, ['L', 'R', 'L'], reason: 'R had no new subs');
    final rebuilt = native.requests.singleWhere((r) => r['op'] == 'build');
    expect(
      [for (final g in rebuilt['groups'] as List) ...g['lights'] as List],
      hasLength(8),
    );
    expect(second.targets.single.nights, 4);
    expect(second.targets.single.directory, ngc.directory);
    expect(notifications.sent.last.message, contains('4 nights'));

    // After a restart the history and the last build are still there.
    final later = launch();
    await later.read(nightEndRunnerProvider).start();
    expect(later.read(nightEndRunsProvider), hasLength(2));
    expect(later.read(nightEndRunsProvider).first.targets.single.nights, 4);
    final job = later.read(darkroomBuildJobsProvider)!;
    expect(job.stage, DarkroomJobStage.done);
    expect(job.target, 'NGC891');
  });

  test(
      'a build held at the framing check survives a restart, opens from '
      'the message, and is delivered and announced once accepted', () async {
    await night(DateTime(2026, 10, 21, 20), ['L', 'R']);
    final tonight = await night(
      DateTime(2026, 10, 22, 20),
      ['L', 'R'],
      runId: ++run,
    );
    native.retained = .55;
    native.limiting = [
      {
        'path': '${folder.path}/R_22_1.fits',
        'group': 'n',
        'retainedWithout': .91,
      },
    ];
    final app = launch();
    dawnEnds(app, tonight, run);
    final held = await nightEndRun(app, 1);
    expect(held.targets.single.build.state, NightEndStepState.waiting);
    expect(held.targets.single.build.detail, contains('R_22_1.fits'));
    expect(native.built, isEmpty);
    final message = notifications.sent.single;
    expect(message.title, 'Masters wait for the framing check: NGC891');
    expect(message.deepLink, 'darkroom_framing:NGC891');
    expect(
      AppRoutes.locationOf(darkroomDestinationForPayload(message.deepLink!)!),
      '/darkroom?tab=targets&target=NGC891&view=framing',
    );
    await app.read(darkroomBuildJobsProvider.notifier).flush();
    await app.read(nightEndRunnerProvider).idle();

    // Skotiq restarts before anyone looks.
    final later = launch();
    await later.read(nightEndRunnerProvider).start();
    final jobs = later.read(darkroomBuildJobsProvider.notifier);
    final review = jobs.reviewHeld('NGC891')!;
    expect(review.stage, DarkroomJobStage.awaitingReview);
    expect(review.nightRunId, held.id);
    await jobs.setMinRetainedArea(.5);
    await jobs.accept();
    await later.read(nightEndCoordinatorProvider).idle();
    final after = later.read(nightEndRunsProvider).first;
    expect(after.targets.single.build.state, NightEndStepState.done);
    expect(after.targets.single.deliver.state, NightEndStepState.done);
    expect(notifications.sent, hasLength(2));
    expect(notifications.sent.last.title, 'Masters ready: NGC891');
    expect(notifications.sent.last.deepLink, 'darkroom_target:NGC891');
  });

  test(
      'a night-end run cut short by a restart carries on at the next '
      'launch', () async {
    await night(DateTime(2026, 10, 21, 20), ['L']);
    final tonight = await night(DateTime(2026, 10, 22, 20), ['L']);
    await DarkroomJobStore(db.darkroomJobsDao).saveNightEndRuns([
      NightEndRun(
        id: 'night-cut-short',
        sessionId: tonight,
        startedAt: DateTime(2026, 10, 23, 6),
        reason: 'dawn ended imaging',
        calibrate: const NightEndStep(NightEndStepState.done),
        targets: const [
          NightEndTarget(
            target: 'NGC891',
            build: NightEndStep(NightEndStepState.running),
          ),
        ],
      ),
    ]);
    final app = launch();
    final run = await nightEndRun(app, 1);
    expect(run.id, 'night-cut-short');
    expect(run.targets.single.build.state, NightEndStepState.done);
    expect(run.targets.single.nights, 2);
    expect(run.targets.single.deliver.state, NightEndStepState.done);
    expect(notifications.sent.single.title, 'Masters ready: NGC891');
  });

  test(
      'a night-end run cut short between its build and its delivery carries '
      'on at the delivery at the next launch, without building again',
      () async {
    final tonight = await night(
      DateTime(2026, 10, 22, 20),
      ['L', 'R'],
      runId: ++run,
    );
    final first = launch();
    dawnEnds(first, tonight, run);
    final built = await nightEndRun(first, 1);
    expect(built.targets.single.build.state, NightEndStepState.done);
    expect(native.built, ['L', 'R']);

    // The process dies after the build was recorded and before anything was
    // delivered or sent: the saved run is exactly what it wrote at that seam.
    await first.read(nightEndRunnerProvider).idle();
    final cut = built
        .copyWith(clearFinishedAt: true, message: NightEndStep.pending)
        .withTarget(
          'NGC891',
          (t) => t.copyWith(deliver: NightEndStep.pending),
        );
    await DarkroomJobStore(db.darkroomJobsDao).saveNightEndRuns([cut]);
    await db
        .customStatement("DELETE FROM darkroom_jobs WHERE kind = 'delivery'");
    native.built.clear();
    notifications.sent.clear();
    for (final entry in drop.listSync()) {
      entry.deleteSync(recursive: true);
    }

    final restarted = launch();
    final resumed = await nightEndRun(restarted, 1);
    expect(resumed.id, built.id);
    expect(native.built, isEmpty,
        reason: 'the masters were finished; only the delivery was owed');
    expect(resumed.targets.single.build.state, NightEndStepState.done);
    expect(resumed.targets.single.deliver.state, NightEndStepState.done);
    expect(drop.listSync(recursive: true).whereType<File>(), isNotEmpty);
    expect(notifications.sent.single.title, 'Masters ready: NGC891');
  });

  /// Whether [source] is in the drop folder, under its delivered name.
  bool dropped(String source) => drop
      .listSync(recursive: true)
      .whereType<File>()
      .any((f) => p.basename(f.path).endsWith(p.basename(source)));

  /// Run a night to its end with every file delivered, then rewrite what it
  /// saved to the seam a process killed in the delivery leaves: the run still
  /// owes the delivery, the delivery row is running, and its journal says the
  /// first [arrived] files arrived, the next one was being sent, and the rest
  /// were never started (every file arrived when [arrived] is null). The folder's watcher has already taken the files
  /// that arrived, so a second send of one puts it back; the others are not
  /// there either.
  Future<({String runId, List<String> files})> killedInTheDelivery({
    required int? arrived,
  }) async {
    final tonight = await night(
      DateTime(2026, 10, 22, 20),
      ['L', 'R'],
      runId: ++run,
    );
    final first = launch();
    dawnEnds(first, tonight, run);
    final done = await nightEndRun(first, 1);
    expect(done.targets.single.deliver.state, NightEndStepState.done);
    await first.read(nightEndRunnerProvider).idle();
    first.dispose();

    final job = (await db
            .customSelect(
                "SELECT id FROM darkroom_jobs WHERE kind = 'delivery'")
            .getSingle())
        .read<int>('id');
    final files = [
      for (final row in await db.customSelect(
          'SELECT file_path FROM delivery_journal WHERE job_id = ? '
          'ORDER BY id',
          variables: [Variable.withInt(job)]).get())
        row.read<String>('file_path'),
    ];
    for (final source in files) {
      expect(dropped(source), isTrue, reason: '$source was delivered');
    }
    for (final f in drop.listSync(recursive: true).whereType<File>()) {
      f.deleteSync();
    }
    await db.customStatement(
      "UPDATE darkroom_jobs SET state = 'running', finished_at = NULL "
      'WHERE id = $job',
    );
    if (arrived != null) {
      expect(files.length, greaterThan(arrived + 1));
      await db.customStatement(
        "UPDATE delivery_journal SET state = 'retrying', delivered_at = NULL, "
        'updated_at = updated_at - 3600 WHERE job_id = ? AND file_path = ?',
        [job, files[arrived]],
      );
      await db.customStatement(
        'DELETE FROM delivery_journal WHERE job_id = ? AND file_path NOT IN '
        '(${List.filled(arrived + 1, '?').join(', ')})',
        [job, ...files.take(arrived + 1)],
      );
    }
    await DarkroomJobStore(db.darkroomJobsDao).saveNightEndRuns([
      done
          .copyWith(clearFinishedAt: true, message: NightEndStep.pending)
          .withTarget(
            'NGC891',
            (t) => t.copyWith(deliver: NightEndStep.pending),
          ),
    ]);
    notifications.sent.clear();
    return (runId: done.id, files: files);
  }

  DeliveryService sweeper() => DeliveryService(
        targets: DeliveryTargetsDao(db),
        journal: DeliveryJournalDao(db),
        transportFactory: (destination, jobId) =>
            WatchedFolderTransport(destination: destination, jobId: jobId),
      );

  /// How many times each of [files] is journalled as arrived, across every
  /// delivery.
  Future<Map<String, int>> arrivals(List<String> files) async => {
        for (final source in files)
          p.basename(source): (await db.customSelect(
                  "SELECT count(*) AS n FROM delivery_journal WHERE "
                  "state = 'delivered' AND file_path = ?",
                  variables: [Variable.withString(source)]).getSingle())
              .read<int>('n'),
      };

  for (final sweepFirst in [false, true]) {
    test(
        'a delivery killed mid-way sends each file once: the files that '
        'arrived are not sent again, the one in flight goes once, and the '
        'rest go with the carried-on run '
        '(${sweepFirst ? 'retry sweep first' : 'carry-on first'})', () async {
      final cut = await killedInTheDelivery(arrived: 1);
      await recoverFromPreviousProcessExit(db);

      if (sweepFirst) await sweeper().sweepDueRetries();
      final restarted = launch();
      final resumed = await nightEndRun(restarted, 1);
      if (!sweepFirst) await sweeper().sweepDueRetries();

      expect(resumed.id, cut.runId);
      expect(resumed.targets.single.deliver.state, NightEndStepState.done);
      expect(dropped(cut.files.first), isFalse,
          reason: 'the file that arrived before the kill is not sent again');
      for (final source in cut.files.skip(1)) {
        expect(dropped(source), isTrue, reason: source);
      }
      expect(await arrivals(cut.files),
          {for (final f in cut.files) p.basename(f): 1});
    });
  }

  test(
      'a run killed after its delivery and before it recorded it sends '
      'nothing again', () async {
    // Every file arrived; only the run's own record was not written.
    final cut = await killedInTheDelivery(arrived: null);
    await recoverFromPreviousProcessExit(db);

    final resumed = await nightEndRun(launch(), 1);
    expect(resumed.targets.single.deliver.state, NightEndStepState.done);
    expect(drop.listSync(recursive: true).whereType<File>(), isEmpty,
        reason: 'the watcher took every file; none is sent again');
    expect(await arrivals(cut.files),
        {for (final f in cut.files) p.basename(f): 1});
  });

  test(
      'with every step but the build switched off, the run says so and '
      'sends nothing', () async {
    await db.settingsDao
        .setSetting(NightEndAutomationSettings.calibrateKey, 'false');
    await db.settingsDao
        .setSetting(NightEndAutomationSettings.deliverKey, 'false');
    await db.settingsDao.setSetting(
      NightEndAutomationSettings.morningMessageKey,
      'false',
    );
    final tonight = await night(
      DateTime(2026, 10, 22, 20),
      ['L'],
      runId: ++run,
    );
    final app = launch();
    dawnEnds(app, tonight, run);
    final result = await nightEndRun(app, 1);
    expect(calibration.reasons, isEmpty);
    expect(result.calibrate.state, NightEndStepState.skipped);
    expect(result.targets.single.build.state, NightEndStepState.done);
    expect(result.targets.single.deliver.state, NightEndStepState.skipped);
    expect(result.message.state, NightEndStepState.skipped);
    expect(notifications.sent, isEmpty);
    expect(drop.listSync(recursive: true), isEmpty);
  });

  test(
      'a build still held when the next night ends is folded into that '
      'night\'s build', () async {
    final first = await night(
      DateTime(2026, 10, 21, 20),
      ['L'],
      runId: ++run,
    );
    native.retained = .55;
    final app = launch();
    dawnEnds(app, first, run);
    final held = await nightEndRun(app, 1);
    expect(held.targets.single.build.state, NightEndStepState.waiting);

    native.retained = .9;
    final second = await night(
      DateTime(2026, 10, 22, 20),
      ['L'],
      runId: ++run,
    );
    dawnEnds(app, second, run);
    final built = await nightEndRun(app, 2);
    expect(built.targets.single.build.state, NightEndStepState.done);
    expect(built.targets.single.nights, 2);
    final earlier =
        app.read(nightEndRunsProvider).singleWhere((r) => r.id == held.id);
    expect(earlier.targets.single.build.state, NightEndStepState.skipped);
    expect(earlier.targets.single.build.detail, contains('Folded'));
    expect(app.read(darkroomHeldBuildsProvider), isEmpty);
    expect(app.read(darkroomBuildJobsProvider)!.stage, DarkroomJobStage.done);
  });
}
