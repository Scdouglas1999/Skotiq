// A stack started from tonight's frames: the reference first, then every
// other frame already on disk, in order. A Stop during that catch-up ends it
// after the frame in flight instead of feeding the rest into a released
// stacker.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/services/live_stack_night.dart';

import '../harness/in_memory_database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/utils.dart';

class _MockLocalBackend extends Mock implements SkotiqBackend {}

class _LocalBackendNotifier extends BackendNotifier {
  _LocalBackendNotifier(super.ref) {
    state = _MockLocalBackend();
  }
}

class _RecordingStackingService extends LocalLiveStackingService {
  _RecordingStackingService(super.logger);

  final calls = <String>[];
  String? missing;
  LiveStackFraming framing = LiveStackFraming.intersection;
  @override
  Future<void> updateLiveConfig(
    LiveStackingConfig config, {
    LiveStackingConfig? editedFrom,
    String? filterKey,
  }) async {
    framing = config.framing;
  }

  /// When set, each add waits for this before answering.
  Completer<void>? gate;

  @override
  Future<LiveStackingStats> start({
    String? referenceImagePath,
    LiveStackingConfig config = const LiveStackingConfig(),
    String? filterKey,
  }) async {
    calls.add('start $referenceImagePath');
    if (missing != null && referenceImagePath == missing) {
      throw StateError('Reference file missing');
    }
    return const LiveStackingStats(stackedFrameCount: 1);
  }

  @override
  Future<LiveStackingResult> addFrameFromFile(
    String imagePath, {
    String? filterKey,
  }) async {
    calls.add('add $imagePath');
    await gate?.future;
    final count = calls.where((c) => c.startsWith('add')).length + 1;
    return LiveStackingResult(
      width: 2,
      height: 1,
      data: const [1, 2],
      stats: LiveStackingStats(stackedFrameCount: count),
    );
  }

  @override
  Future<LiveStackingResult> getCurrentResult({
    String? filterKey,
    int? maxDimension,
  }) async =>
      LiveStackingResult(
        width: framing == LiveStackFraming.intersection ? 2 : 3,
        height: 1,
        originX: framing == LiveStackFraming.intersection ? 1 : 0,
        referenceWidth: 3,
        referenceHeight: 1,
        data: framing == LiveStackFraming.intersection ? [1, 2] : [0, 1, 2],
        stats: const LiveStackingStats(stackedFrameCount: 1),
        filterKey: filterKey ?? kDefaultLiveStackFilterKey,
        revision: framing == LiveStackFraming.intersection ? 1 : 2,
      );

  @override
  Future<void> stop({String? filterKey}) async {
    calls.add('stop');
  }
}

void main() {
  late _RecordingStackingService service;
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(_LocalBackendNotifier.new),
        loggingServiceProvider.overrideWithValue(LoggingService()),
        liveStackingServiceProvider.overrideWith((ref) {
          service = _RecordingStackingService(ref.read(loggingServiceProvider));
          return service;
        }),
      ],
    );
    addTearDown(container.dispose);
  });

  test(
    'reframing refreshes every existing slot and survives a new notifier',
    () async {
      final notifier = container.read(liveStackingProvider.notifier);
      await notifier.startFromFile('b.fits', filterKey: 'B');
      await notifier.startFromFile('l.fits', filterKey: 'L');
      notifier.selectFilter('B');
      expect(
        container.read(liveStackingProvider).activeFilterStack!.originX,
        1,
      );
      await notifier.applyConfig(
        container
            .read(liveStackingProvider)
            .config
            .copyWith(framing: LiveStackFraming.reference),
      );
      final state = container.read(liveStackingProvider);
      expect(state.selectedFilterKey, 'B');
      expect(state.availableFilters, unorderedEquals(['B', 'L']));
      for (final slot in state.filterStacks.values) {
        expect(slot.originX, 0);
        expect(slot.previewWidth, 3);
        expect(slot.referenceWidth, 3);
        expect(slot.stats.stackedFrameCount, 1);
      }
      expect(service.calls.where((s) => s.startsWith('start')).length, 2);
      expect(
        await container
            .read(settingsDaoProvider)
            .getSetting('live_stack_framing'),
        'reference',
      );
      await notifier.stop();
      container.invalidate(liveStackingProvider);
      expect(
        (await container.read(liveStackingProvider.notifier).defaultConfig())
            .framing,
        LiveStackFraming.reference,
      );
    },
  );

  // Field test 2026-12-16 (finding 32): the alignment limit from star size
  // is off as shipped, and once set it is saved, so the next stack and the
  // next start of the app take it.
  test('the alignment limit from star size is saved across restarts', () async {
    final notifier = container.read(liveStackingProvider.notifier);
    expect((await notifier.defaultConfig()).maxAlignmentResidualHfr, 0);
    await notifier.applyConfig(
      container
          .read(liveStackingProvider)
          .config
          .copyWith(maxAlignmentResidualHfr: 0.6),
    );
    expect(
      await container
          .read(settingsDaoProvider)
          .getSetting('live_stack_max_alignment_residual_hfr'),
      '0.6',
    );
    container.invalidate(appSettingsProvider);
    container.invalidate(liveStackingProvider);
    expect(
      (await container.read(liveStackingProvider.notifier).defaultConfig())
          .maxAlignmentResidualHfr,
      0.6,
    );
    // A preset tunes alignment and rejection and keeps the limit.
    final preset = LiveStackingPreset.strictQuality.applyTo(
      container.read(liveStackingProvider).config,
    );
    expect(preset.maxAlignmentResidualHfr, 0.6);
  });

  test(
    'arming mid-run replays tonight’s kept lights into their filter slots',
    () async {
      final db = container.read(databaseProvider);
      final profile = await db.equipmentProfilesDao.createProfile(
        EquipmentProfilesCompanion.insert(name: 'Test rig'),
      );
      final target = await db.targetsDao.findOrCreateByName(
        name: 'IC342',
        raHours: 3,
        decDegrees: 68,
      );
      final otherTarget = await db.targetsDao.findOrCreateByName(
        name: 'M42',
        raHours: 5,
        decDegrees: -5,
      );
      final firstRun = await db.sessionsDao.startSession(
        name: 'First run',
        profileId: profile,
      );
      await db.sessionsDao.endSession(firstRun);
      final session = await db.sessionsDao.startSession(
        name: 'Test night',
        profileId: profile,
      );
      container
          .read(runRecordProvider.notifier)
          .updateProgress(currentTarget: 'IC342');
      container
          .read(sessionStateProvider.notifier)
          .mirrorHostSession(
            SessionState(isActive: true, dbSessionId: session),
          );
      final now = DateTime.now();
      for (final (i, filter, type, kept, bin) in [
        (0, 'L', FrameType.light, true, 1),
        (1, 'L', FrameType.light, true, 1),
        (2, 'R', FrameType.light, true, 1),
        (3, 'L', FrameType.dark, true, 1),
        (4, 'L', FrameType.light, false, 1),
        (5, 'L', FrameType.light, true, 2),
        (6, 'L', FrameType.light, true, 1),
        (7, 'L', FrameType.light, true, 1),
        (8, 'L', FrameType.light, true, 1),
      ]) {
        await db.imagesDao.insertFrame(
          FrameRow(
            filePath: '/night/$i.fits',
            frameType: type,
            exposureDuration: 120,
            capturedAt: i == 8 ? now.subtract(const Duration(days: 1)) : now,
            sessionId: i == 1 ? firstRun : session,
            targetId: i == 7 ? otherTarget : target,
            filter: filter,
            binX: bin,
            binY: bin,
            isAccepted: kept,
            producingNodeId: 'exp',
          ),
        );
      }
      final stack = container.read(liveStackingProvider.notifier);
      final pending = Completer<void>();
      container
          .read(frameRegistrationTrackerProvider)
          .track('/night/6.fits', pending.future);
      container.read(liveStackingServiceProvider);
      service.missing = '/night/0.fits';
      await stack.arm();
      final overlap = stack.addFrameFromFile('/night/6.fits', captured: true);
      await db.imagesDao.insertFrame(
        FrameRow(
          filePath: '/night/9.fits',
          frameType: FrameType.light,
          exposureDuration: 120,
          capturedAt: now,
          sessionId: session,
          filter: 'R',
          targetId: target,
          producingNodeId: 'exp',
        ),
      );
      final incoming = stack.addFrameFromFile('/night/9.fits', captured: true);
      pending.complete();
      await Future.wait([stack.queuedFrames, overlap, incoming]);
      expect(service.calls, [
        'start /night/0.fits',
        'start /night/1.fits',
        'start /night/2.fits',
        'add /night/6.fits',
        'add /night/9.fits',
      ]);
      expect(
        container
            .read(liveStackingProvider)
            .frameLog
            .any((e) => !e.accepted && e.sourceLabel == '0.fits'),
        isTrue,
      );
      expect(
        container.read(liveStackingProvider).availableFilters,
        containsAll(['L', 'R']),
      );
    },
  );

  test(
    'the site’s noon bounds the night even when the host clock is elsewhere',
    () {
      final night = LiveStackNight(
        1,
        DateTime.utc(2026, 12, 3, 18),
        longitude: 135,
      );
      expect(night.window.start.toUtc(), DateTime.utc(2026, 12, 3, 3));
      expect(night.window.end.toUtc(), DateTime.utc(2026, 12, 4, 3));
    },
  );

  for (final named in [false, true]) {
    test('arm before the first target frame, named at arm = $named', () async {
      final db = container.read(databaseProvider);
      final session = await db.sessionsDao.startSession();
      container
          .read(sessionStateProvider.notifier)
          .mirrorHostSession(
            SessionState(isActive: true, dbSessionId: session),
          );
      Future<void> record(String path, int? targetId) async {
        await db.imagesDao.insertFrame(
          FrameRow(
            filePath: path,
            producingNodeId: 'expose',
            targetId: targetId,
            frameType: FrameType.light,
            exposureDuration: 30,
            capturedAt: DateTime.now(),
            sessionId: session,
          ),
        );
      }

      if (named) {
        container
            .read(runRecordProvider.notifier)
            .updateProgress(currentTarget: 'M42');
        // An unknown target cannot claim an unrelated unattributed light.
        await record('/older-unknown.fits', null);
      }
      final stack = container.read(liveStackingProvider.notifier);
      await stack.arm();
      await stack.queuedFrames;
      expect(service.calls, isEmpty);
      final target = await db.targetsDao.findOrCreateByName(
        name: 'M42',
        raHours: 5,
        decDegrees: -5,
      );
      await record('/first.fits', target);
      await stack.addFrameFromFile('/first.fits', captured: true);
      final other = await db.targetsDao.findOrCreateByName(
        name: 'IC342',
        raHours: 3,
        decDegrees: 68,
      );
      await record('/other.fits', other);
      await stack.addFrameFromFile('/other.fits', captured: true);
      await record('/second.fits', target);
      await stack.addFrameFromFile('/second.fits', captured: true);
      expect(service.calls, ['start /first.fits', 'add /second.fits']);
    });
  }

  test(
    'resetting while armed and waiting for the first light stays ready',
    () async {
      final stack = container.read(liveStackingProvider.notifier);
      await stack.arm();
      await stack.reset();
      final state = container.read(liveStackingProvider);
      expect(state.isArmed, isTrue);
      expect(state.errorMessage, isNull);
      expect(service.calls, isEmpty);
    },
  );

  test(
    'stopping before pending registrations finish cancels historical and incoming work',
    () async {
      final db = container.read(databaseProvider);
      final session = await db.sessionsDao.startSession();
      container
          .read(sessionStateProvider.notifier)
          .mirrorHostSession(
            SessionState(isActive: true, dbSessionId: session),
          );
      await db.imagesDao.insertFrame(
        FrameRow(
          filePath: '/first.fits',
          frameType: FrameType.light,
          exposureDuration: 30,
          capturedAt: DateTime.now(),
          sessionId: session,
          producingNodeId: 'exp',
        ),
      );
      final stack = container.read(liveStackingProvider.notifier);
      final pending = Completer<void>();
      container
          .read(frameRegistrationTrackerProvider)
          .track('/pending.fits', pending.future);
      await stack.arm();
      final incoming = stack.addFrameFromFile('/first.fits', captured: true);
      final stop = stack.stop();
      pending.complete();
      await Future.wait([incoming, stop]);
      expect(service.calls, ['stop']);
    },
  );

  test('the reference starts the stack and the rest join in order', () async {
    final notifier = container.read(liveStackingProvider.notifier);

    await notifier.startFromFrames('/n/f2.fits', ['/n/f1.fits', '/n/f3.fits']);

    expect(service.calls, [
      'start /n/f2.fits',
      'add /n/f1.fits',
      'add /n/f3.fits',
    ]);
    final state = container.read(liveStackingProvider);
    expect(state.status, LiveStackingStatus.running);
    expect(state.referenceImagePath, '/n/f2.fits');
    expect(state.stats.stackedFrameCount, 3);
  });

  test(
    'Stop during the catch-up adds nothing after the frame in flight',
    () async {
      final notifier = container.read(liveStackingProvider.notifier);
      container.read(liveStackingServiceProvider);
      service.gate = Completer<void>();

      final start = notifier.startFromFrames('/n/f1.fits', [
        '/n/f2.fits',
        '/n/f3.fits',
        '/n/f4.fits',
      ]);
      await pumpEventQueue();
      expect(service.calls.last, 'add /n/f2.fits');

      final stop = notifier.stop();
      service.gate!.complete();
      await Future.wait([start, stop]);

      expect(service.calls, ['start /n/f1.fits', 'add /n/f2.fits', 'stop']);
      expect(
        container.read(liveStackingProvider).status,
        LiveStackingStatus.idle,
      );
    },
  );
}
