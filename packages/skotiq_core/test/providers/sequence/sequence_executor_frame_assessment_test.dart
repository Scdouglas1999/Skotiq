// The run record of a night is built from the grader's verdicts and the frame
// watch's later assessment of each frame. Run 37 (2026-10-23/24) recorded
// 192 frames with 49 rejects, yet its session row read 192 successful, 0
// failed, no autofocus and no guide RMS, and no frame carried its solve.
// These tests replay that night's counts through the executor's event path.

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/sequencer_wire.dart';
import '../../mocks/mock_backend.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart'
    as bridge_event;
import 'package:skotiq_core/src/models/sequence/run_frame_assessment.dart';

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

const _nodeId = 'lights-node';

bridge_event.SkotiqEvent _event(String type, Map<String, dynamic> data) =>
    bridge_event.SkotiqEvent(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      severity: bridge_event.EventSeverity.info,
      category: bridge_event.EventCategory.sequencer,
      eventType: type,
      data: data,
    );

bridge_event.SkotiqEvent _graded({
  required String path,
  required double secs,
  required bool accepted,
}) => frameVerdictEvent(
  accepted: accepted,
  nodeId: _nodeId,
  path: path,
  hfr: 2.3,
  starCount: 900,
  reason: 'eccentricity 0.84 exceeds threshold 0.80',
  capture: testCapture(exposureSecs: secs),
);

bridge_event.SkotiqEvent _assessed(Map<String, Object?> detail) => _event(
  'FrameWatchReport',
  {'kind': frameAssessedReportKind, 'payload_json': jsonEncode(detail)},
);

bridge_event.SkotiqEvent _autofocus(String nodeId) =>
    _event('InstructionProgress', {
      'node_id': nodeId,
      'instruction': 'Autofocus',
      'progress_percent': 100.0,
      'report': {'kind': 'Autofocus', 'step': 9, 'total_steps': 9},
    });

/// Run 37's frames per filter: (count, rejected, exposure seconds).
const _run37 = <String, (int, int, double)>{
  'L': (48, 10, 90),
  'R': (48, 17, 120),
  'G': (48, 14, 120),
  'B': (48, 8, 120),
};

String _path(String filter, int i, {required bool accepted}) => accepted
    ? '/captures/NGC0891/${filter}_$i.fits'
    : '/captures/NGC0891/Reject/${filter}_$i.fits';

void main() {
  setUpAll(registerMocktailFallbackValues);

  late MockBackend backend;
  late StreamController<bridge_event.SkotiqEvent> eventController;
  late SkotiqDatabase db;

  setUp(() {
    backend = MockBackend();
    eventController = StreamController<bridge_event.SkotiqEvent>.broadcast();
    when(() => backend.eventStream).thenAnswer((_) => eventController.stream);
    when(
      () => backend.polarAlignmentEvents,
    ).thenAnswer((_) => const Stream.empty());
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await eventController.close();
    await db.close();
  });

  (ProviderContainer, SequenceExecutor) build() {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(runRecordProvider.notifier).setStats(SequenceRunStats());
    return (container, container.read(sequenceExecutorProvider));
  }

  Future<void> settle() async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Pump run 37's 192 graded frames and seven autofocus sweeps.
  void pumpRun37(SequenceExecutor executor) {
    for (final entry in _run37.entries) {
      final (count, rejected, secs) = entry.value;
      // The run names the filter as each frame starts; the verdict does not.
      executor.handleSequencerEventForTest(
        _event('ExposureStarted', {
          'frame': 1,
          'total': count,
          'filter': entry.key,
          'duration_secs': secs,
        }),
      );
      for (var i = 0; i < count; i++) {
        final accepted = i >= rejected;
        executor.handleSequencerEventForTest(
          _graded(
            path: _path(entry.key, i, accepted: accepted),
            secs: secs,
            accepted: accepted,
          ),
        );
      }
    }
    for (var i = 0; i < 7; i++) {
      final node = 'trigger:af-interval:autofocus-$i';
      executor.handleSequencerEventForTest(_autofocus(node));
      executor.handleSequencerEventForTest(
        _event('NodeCompleted', {'node_id': node, 'status': 'success'}),
      );
    }
  }

  test('the session row counts run 37 the way the run stats do', () async {
    final (container, executor) = build();
    final session = container.read(sessionStateProvider.notifier);
    await session.startSession(targetName: 'NGC0891');
    final sessionId = container.read(sessionStateProvider).dbSessionId!;

    pumpRun37(executor);
    await settle();
    await session.endSession(status: SessionStatus.aborted);
    await settle();

    final stats = container.read(liveSequenceStatsProvider)!;
    expect(stats.framesCaptured, 192);
    expect(stats.framesRejected, 49);
    expect(stats.integrationSecs, closeTo(16020, 1e-6));
    expect(stats.autofocusRuns, 7);

    final row = (await db.sessionsDao.getSessionById(sessionId))!;
    expect(row.totalExposures, 192);
    expect(row.successfulExposures, 143);
    expect(row.failedExposures, 49);
    expect(row.totalIntegrationSecs, closeTo(16020, 1e-6));
    expect(row.autofocusCount, 7);
  });

  test('an excluded frame leaves integration in the stats, the session and '
      'its row; the rest of the assessment lands on the rows', () async {
    final (container, executor) = build();
    final session = container.read(sessionStateProvider.notifier);
    await session.startSession(targetName: 'NGC0891');
    final sessionId = container.read(sessionStateProvider).dbSessionId!;

    pumpRun37(executor);
    // Every accepted frame reports its guide RMS: half at 0.8, half at 1.2.
    var n = 0;
    for (final entry in _run37.entries) {
      final (count, rejected, secs) = entry.value;
      for (var i = rejected; i < count; i++) {
        final obstructed = entry.key == 'B' && i >= count - 5;
        executor.handleSequencerEventForTest(
          _assessed({
            'save_path': _path(entry.key, i, accepted: true),
            'filter': entry.key,
            'exposure_secs': secs,
            'was_accepted': true,
            'solve_attempted': true,
            'plate_solved': true,
            'solved_ra_deg': 35.639,
            'solved_dec_deg': 42.349,
            'solved_rotation_deg': 12.5,
            'solved_pixel_scale': 1.12,
            'offset_arcmin': 0.4,
            'guide_rms_ra': 0.5,
            'guide_rms_dec': 0.6,
            'guide_rms_total': (n++).isEven ? 0.8 : 1.2,
            'background_adu': 812.0,
            'star_count': obstructed ? 120 : 900,
            'altitude_deg': 64.0,
            'azimuth_deg': 286.0,
            'pier_side': 'East',
            'off_target': false,
            'obstructed': obstructed,
            'exclusion_reason': obstructed
                ? '$frameExclusionObstructedPrefix star count fell to 13% '
                      'with the sky background unchanged'
                : null,
          }),
        );
      }
    }
    await settle();
    await session.endSession(status: SessionStatus.aborted);
    await settle();

    final stats = container.read(liveSequenceStatsProvider)!;
    expect(stats.framesRejected, 54);
    expect(stats.integrationSecs, closeTo(16020 - 5 * 120, 1e-6));
    final blue = stats.targetBreakdown.values.single['B']!;
    expect(blue.rejected, 13);
    expect(blue.integrationSecs, closeTo(4800 - 600, 1e-6));

    final row = (await db.sessionsDao.getSessionById(sessionId))!;
    expect(row.totalExposures, 192);
    expect(row.successfulExposures, 138);
    expect(row.failedExposures, 54);
    expect(row.totalIntegrationSecs, closeTo(15420, 1e-6));
    // 143 frames reported guide RMS: 72 at 0.8 and 71 at 1.2.
    expect(row.avgGuidingRms, closeTo((72 * 0.8 + 71 * 1.2) / 143, 1e-9));

    final obstructedRow = (await db.imagesDao.getLatestImageByFilePath(
      _path('B', 47, accepted: true),
    ))!;
    expect(obstructedRow.isAccepted, isFalse);
    expect(
      frameExclusionKindOf(obstructedRow.rejectionReason),
      FrameExclusionKind.obstructed,
    );

    final keptRow = (await db.imagesDao.getLatestImageByFilePath(
      _path('L', 20, accepted: true),
    ))!;
    expect(keptRow.isAccepted, isTrue);
    expect(keptRow.isPlateSolved, isTrue);
    // Rows keep RA in hours.
    expect(keptRow.solvedRa, closeTo(35.639 / 15, 1e-9));
    expect(keptRow.solvedDec, closeTo(42.349, 1e-9));
    expect(keptRow.solvedPixelScale, closeTo(1.12, 1e-9));
    expect(keptRow.background, closeTo(812, 1e-9));
    // The row records the guide RMS the frame's header states, per axis
    // and total, in pixels.
    expect(
      keptRow.guidingRmsTotal,
      anyOf(closeTo(0.8, 1e-9), closeTo(1.2, 1e-9)),
    );
    expect(keptRow.guidingRmsRa, closeTo(0.5, 1e-9));
    expect(keptRow.guidingRmsDec, closeTo(0.6, 1e-9));
  });

  test('an exclusion of a graded reject keeps its grader reason and moves no '
      'count', () async {
    final (container, executor) = build();
    const path = '/captures/NGC0891/Reject/R_3.fits';
    executor.handleSequencerEventForTest(
      _graded(path: path, secs: 120, accepted: false),
    );
    executor.handleSequencerEventForTest(
      _assessed({
        'save_path': path,
        'was_accepted': false,
        'solve_attempted': true,
        'plate_solved': false,
        'off_target': true,
        'obstructed': false,
        'exclusion_reason':
            '$frameExclusionOffTargetPrefix 31.6 arcmin from '
            'NGC 891',
      }),
    );
    await settle();

    final stats = container.read(liveSequenceStatsProvider)!;
    expect(stats.framesRejected, 1);
    final row = (await db.imagesDao.getLatestImageByFilePath(path))!;
    expect(row.isAccepted, isFalse);
    expect(row.isPlateSolved, isFalse);
    expect(
      row.rejectionReason,
      'eccentricity 0.84 exceeds threshold 0.80; '
      '$frameExclusionOffTargetPrefix 31.6 arcmin from NGC 891',
    );
    expect(
      frameExclusionKindOf(row.rejectionReason),
      FrameExclusionKind.offTarget,
    );
  });

  // Finding 40 of 2026-12-16: frames marked Off target afterward stayed in
  // the capture folder. The host now moves them to the reject folder, and
  // the row follows the file.
  test(
    'an excluded frame the host moved is recorded at its new path',
    () async {
      final (container, executor) = build();
      const path = '/captures/M42/M42_R_2026-12-17_0001.fits';
      const moved = '/captures/M42/Reject/M42_R_2026-12-17_0001_2.fits';
      executor.handleSequencerEventForTest(
        _graded(path: path, secs: 15, accepted: true),
      );
      executor.handleSequencerEventForTest(
        _assessed({
          'save_path': path,
          'was_accepted': true,
          'solve_attempted': true,
          'plate_solved': true,
          'off_target': true,
          'obstructed': false,
          'exclusion_reason':
              '$frameExclusionOffTargetPrefix center 1.2 arcmin from the first '
              'frame (limit 0.5 arcmin)',
          'moved_to': moved,
        }),
      );
      await settle();

      final images = container.read(imagesDaoProvider);
      expect(await images.getLatestImageByFilePath(path), isNull);
      final row = (await images.getLatestImageByFilePath(moved))!;
      expect(row.isAccepted, isFalse);
      expect(row.fileName, 'M42_R_2026-12-17_0001_2.fits');
      // The thumbnail moved with the frame. These frames are not on disk, so
      // the sidecar writer clears the stamp; it never names the old folder.
      expect(
        await images.getThumbnailPath(row.id),
        anyOf(isNull, '$moved.thumb.jpg'),
      );
      expect(
        frameExclusionKindOf(row.rejectionReason),
        FrameExclusionKind.offTarget,
      );
    },
  );

  test('an assessment for a frame with no row is logged, not dropped '
      'silently', () async {
    final (container, executor) = build();
    final messages = <String>[];
    final sub = container
        .read(loggingServiceProvider)
        .logEntryStream
        .listen((e) => messages.add(e.message));
    addTearDown(sub.cancel);
    executor.handleSequencerEventForTest(
      _assessed({
        'save_path': '/captures/never/recorded.fits',
        'was_accepted': true,
        'solve_attempted': false,
        'plate_solved': false,
        'off_target': false,
        'obstructed': false,
      }),
    );
    await settle();
    expect(
      messages.any((m) => m.contains('matched no recorded frame')),
      isTrue,
    );
  });

  test('a confirmed obstruction is learned for the run\'s site', () async {
    final (container, executor) = build();
    await container.read(frameWatchSettingsProvider.future);
    executor.handleSequencerEventForTest(
      _event('FrameWatchReport', {
        'kind': horizonObstructionReportKind,
        'payload_json': jsonEncode({
          'altitude_deg': 64.0,
          'azimuth_deg': 286.2,
          'target_name': 'NGC 891',
          'latitude': 43.1,
          'longitude': -77.6,
          'verdict': 'obstruction',
          'action': 'next_target',
          'message': 'Trees at alt 64.0 deg, az 286.2 deg. Moving on.',
        }),
      }),
    );
    await settle();

    final settings = container.read(frameWatchSettingsProvider).value!;
    final points = settings.pointsForSite(43.12, -77.58);
    expect(points, hasLength(1));
    expect(points.single.azimuthDeg, closeTo(286.2, 1e-9));
    expect(points.single.targetName, 'NGC 891');
    expect(settings.pointsForSite(44.0, -77.6), isEmpty);
    expect(
      container.read(liveSequenceStatsProvider)!.warningMessages,
      contains('Trees at alt 64.0 deg, az 286.2 deg. Moving on.'),
    );
    final stored = await db.settingsDao.getSetting(
      'learned_horizon_points_json',
    );
    expect(stored, contains('286.2'));
  });

  test('a saved frame and its assessment notify linked viewers', () async {
    final (container, executor) = build();
    await container
        .read(sessionStateProvider.notifier)
        .startSession(targetName: 'NGC0891');
    final remote = <bridge_event.SkotiqEvent>[];
    container.read(hostMutationEventHubProvider).wsBroadcast = remote.add;

    const kept = '/captures/kept.fits';
    const rejected = '/captures/rejected.fits';
    executor.handleSequencerEventForTest(
      _graded(path: kept, secs: 60, accepted: true),
    );
    await executor.liveStackingFeedSettledForTest;
    executor.handleSequencerEventForTest(
      frameVerdictEvent(
        accepted: false,
        nodeId: _nodeId,
        path: rejected,
        frame: 2,
        capture: testCapture(exposureSecs: 60),
      ),
    );
    await executor.liveStackingFeedSettledForTest;

    final images = container.read(imagesDaoProvider);
    final keptRow = (await images.getImageByFilePath(kept))!;
    final rejectedRow = (await images.getImageByFilePath(rejected))!;
    final created = remote
        .where(
          (event) =>
              event.data['entityType'] == HostMutationEntity.capturedImage &&
              event.data['action'] == HostMutationAction.created,
        )
        .toList();
    expect(created.map((event) => event.data['entityId']), [
      keptRow.id.toString(),
      rejectedRow.id.toString(),
    ]);

    final before = remote.length;
    executor.handleSequencerEventForTest(
      _assessed({'save_path': kept, 'background_adu': 1234}),
    );
    await executor.liveStackingFeedSettledForTest;
    final next = remote
        .skip(before)
        .where(
          (event) =>
              event.data['entityType'] == HostMutationEntity.capturedImage,
        )
        .single;
    expect(next.data['action'], HostMutationAction.updated);
    expect(next.data['entityId'], keptRow.id.toString());
    expect(
      remote.where(
        (event) => event.data['entityType'] == HostMutationEntity.capturedImage,
      ),
      hasLength(3),
    );
  });
}
