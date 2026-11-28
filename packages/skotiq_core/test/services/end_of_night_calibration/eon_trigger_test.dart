import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' show SequencerNightEnd;

import '../../mocks/mock_backend.dart';
import 'eon_service_test.dart' show FakeRig;
import 'package:skotiq_core/src/models/backend/backend_types.dart'
    as bridge_event;

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

void main() {
  group('classifyRunEnd', () {
    test('a completed plan ends the night', () {
      expect(
        classifyRunEnd(
          runStatus: SequenceRunStatus.completed,
          stopOrigin: null,
          nightEnding: false,
        ),
        EonEndReason.targetsComplete,
      );
    });

    test('the dawn trigger ends the night', () {
      expect(
        classifyRunEnd(
          runStatus: SequenceRunStatus.stopped,
          stopOrigin: 'dawn_approaching',
          nightEnd: SequencerNightEnd.dawn,
          nightEnding: false,
        ),
        EonEndReason.dawn,
      );
    });

    test('a dawn park filed as aborted ends the night', () {
      // The native side files a stop it made itself (the dawn trigger's park)
      // as `aborted`, not `stopped`.
      expect(
        classifyRunEnd(
          runStatus: SequenceRunStatus.aborted,
          stopOrigin: 'dawn_approaching',
          nightEnd: SequencerNightEnd.dawn,
          nightEnding: true,
        ),
        EonEndReason.dawn,
      );
    });

    test(
      'a failed run ends the night only after a confirmed night-end park',
      () {
        for (final (origin, nightEnd) in [
          ('dawn_approaching', SequencerNightEnd.dawn),
          ('obstruction', SequencerNightEnd.obstruction),
        ]) {
          expect(
            classifyRunEnd(
              runStatus: SequenceRunStatus.failed,
              stopOrigin: origin,
              nightEnd: nightEnd,
              nightEnding: true,
              parked: true,
            ),
            isNotNull,
          );
          expect(
            classifyRunEnd(
              runStatus: SequenceRunStatus.failed,
              stopOrigin: origin,
              nightEnd: nightEnd,
              nightEnding: true,
              parked: false,
            ),
            isNull,
          );
        }
        expect(
          classifyRunEnd(
            runStatus: SequenceRunStatus.failed,
            stopOrigin: 'operator',
            nightEnding: true,
            parked: true,
          ),
          isNull,
        );
      },
    );

    test('an obstruction park ends the night at any hour', () {
      for (final status in [
        SequenceRunStatus.aborted,
        SequenceRunStatus.stopped,
      ]) {
        expect(
          classifyRunEnd(
            runStatus: status,
            stopOrigin: 'obstruction',
            nightEnd: SequencerNightEnd.obstruction,
            nightEnding: false,
          ),
          EonEndReason.obstruction,
          reason: status.token,
        );
      }
    });

    test('a weather or safety stop ends the night only at dawn', () {
      for (final origin in ['weather_unsafe', 'safety', null]) {
        expect(
          classifyRunEnd(
            runStatus: SequenceRunStatus.stopped,
            stopOrigin: origin,
            nightEnding: true,
          ),
          EonEndReason.dawn,
          reason: '$origin',
        );
        expect(
          classifyRunEnd(
            runStatus: SequenceRunStatus.stopped,
            stopOrigin: origin,
            nightEnding: false,
          ),
          isNull,
          reason: '$origin',
        );
      }
    });

    test('an operator stop or a failure leaves the night open', () {
      expect(
        classifyRunEnd(
          runStatus: SequenceRunStatus.stopped,
          stopOrigin: 'operator',
          nightEnding: true,
        ),
        isNull,
      );
      expect(
        classifyRunEnd(
          runStatus: SequenceRunStatus.failed,
          stopOrigin: null,
          nightEnding: true,
        ),
        isNull,
      );
    });
  });

  group('isNightEnding', () {
    // The owner's site, the morning of 2026-10-22: astronomical dawn 05:48
    // EDT (09:48 UTC).
    const lat = 39.97;
    const lon = -75.36;

    test('true in the half hour before astronomical dawn and after it', () {
      expect(
        isNightEnding(
          time: DateTime.utc(2026, 10, 22, 9, 25),
          latitude: lat,
          longitude: lon,
        ),
        isTrue,
      );
      expect(
        isNightEnding(
          time: DateTime.utc(2026, 10, 22, 11, 0),
          latitude: lat,
          longitude: lon,
        ),
        isTrue,
      );
    });

    test('false in the middle of the night and at dusk', () {
      expect(
        isNightEnding(
          time: DateTime.utc(2026, 10, 22, 6, 0),
          latitude: lat,
          longitude: lon,
        ),
        isFalse,
      );
      expect(
        isNightEnding(
          time: DateTime.utc(2026, 10, 22, 23, 0),
          latitude: lat,
          longitude: lon,
        ),
        isFalse,
      );
    });
  });

  group('EndOfNightCalibrationCoordinator', () {
    late SkotiqDatabase db;
    late FakeRig rig;
    late ProviderContainer container;
    late MockBackend backend;

    setUpAll(registerMocktailFallbackValues);

    setUp(() async {
      db = SkotiqDatabase.forTesting(NativeDatabase.memory());
      rig = FakeRig()..runGate = Completer<void>();
      backend = MockBackend();
      when(
        () => backend.eventStream,
      ).thenAnswer((_) => const Stream<bridge_event.SkotiqEvent>.empty());
      container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          backendProvider.overrideWith(
            (ref) => _TestBackendNotifier(ref, backend),
          ),
          endOfNightCalibrationProvider.overrideWith(
            (ref) => EndOfNightCalibrationService(
              rig,
              () => EonSettings.load(ref.read(settingsDaoProvider)),
            ),
          ),
        ],
      );
      container.read(endOfNightCalibrationCoordinatorProvider);
    });

    tearDown(() async {
      if (!rig.runGate!.isCompleted) rig.runGate!.complete();
      container.dispose();
      await db.close();
    });

    Future<void> recordRunFrame(int runId, FrameType frameType) async {
      await ImagesDao(db).insertSequenceFrame(
        filePath: '/n/${frameType.record}-$runId.fits',
        fileName: '${frameType.record}-$runId.fits',
        fileFormat: 'fits',
        exposureDuration: 90,
        capturedAt: DateTime.now(),
        isAccepted: true,
        producingNodeId: 'node',
        producingRunId: '$runId',
        frameType: frameType,
      );
    }

    void finishRun(int generation, int runId, SequenceRunStatus status) {
      container
          .read(runRecordProvider.notifier)
          .publishTerminal(
            SequenceTerminalRunResult(
              generation: generation,
              outcome: SequenceExecutionState.completed,
              runStatus: status,
              runId: runId,
              dbSessionId: null,
            ),
          );
    }

    Future<void> settle() async {
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    Future<void> enable(bool on) => container
        .read(settingsDaoProvider)
        .setSetting(EonSettings.enabledKey, '$on');

    test('a completed imaging run starts the step when it is on', () async {
      await enable(true);
      await recordRunFrame(7, FrameType.light);
      finishRun(1, 7, SequenceRunStatus.completed);
      await settle();
      expect(rig.calls, contains('run'));
      expect(
        container.read(endOfNightCalibrationProvider).report?.reason,
        EonEndReason.targetsComplete.description,
      );
    });

    test(
      'a run started while the step waits for a cap ends the wait',
      () async {
        await enable(true);
        rig.wheel = null;
        await recordRunFrame(7, FrameType.light);
        finishRun(1, 7, SequenceRunStatus.completed);
        await settle();
        expect(
          container.read(endOfNightCalibrationProvider.notifier).waitingForCap,
          isTrue,
        );
        container
            .read(runRecordProvider.notifier)
            .setLifecycle(SequenceExecutionState.running);
        await settle();
        final status = container.read(endOfNightCalibrationProvider);
        expect(status.phase, EonPhase.skipped);
        expect(status.message, contains('another run started'));
        expect(rig.calls, isNot(contains('run')));
      },
    );

    test('nothing starts while the setting is off', () async {
      await enable(false);
      await recordRunFrame(7, FrameType.light);
      finishRun(1, 7, SequenceRunStatus.completed);
      await settle();
      expect(rig.calls, isEmpty);
    });

    test('a run that took no lights does not start it', () async {
      await enable(true);
      await recordRunFrame(8, FrameType.dark);
      finishRun(1, 8, SequenceRunStatus.completed);
      await settle();
      expect(rig.calls, isEmpty);
    });

    test('an operator stop does not start it; the dawn trigger does', () async {
      await enable(true);
      await recordRunFrame(9, FrameType.light);
      container
          .read(runRecordProvider.notifier)
          .setStopEvidence(
            const SequenceStopDecision(SequenceStopAuthor.operatorPress),
          );
      finishRun(1, 9, SequenceRunStatus.stopped);
      await settle();
      expect(rig.calls, isEmpty);

      container
          .read(runRecordProvider.notifier)
          .setStopEvidence(
            const SequenceStopDecision(
              SequenceStopAuthor.system,
              origin: 'dawn_approaching',
              parked: true,
              nightEnd: SequencerNightEnd.dawn,
            ),
          );
      finishRun(2, 9, SequenceRunStatus.stopped);
      await settle();
      expect(rig.calls, contains('run'));
    });

    test('the dawn park, retaining an earlier failure, starts it', () async {
      await enable(true);
      await recordRunFrame(10, FrameType.light);
      container
          .read(runRecordProvider.notifier)
          .setStopEvidence(
            const SequenceStopDecision(
              SequenceStopAuthor.system,
              origin: 'dawn_approaching',
              parked: true,
              nightEnd: SequencerNightEnd.dawn,
            ),
          );
      container.read(mountStateProvider.notifier).setConnecting('mount');
      when(() => backend.getMountStatus('mount')).thenAnswer(
        (_) async => MountStatus.fromJson({'connected': true, 'parked': true}),
      );
      container.read(shutdownWarmUpDeferredProvider.notifier).state = true;
      finishRun(1, 10, SequenceRunStatus.failed);
      await settle();
      expect(rig.calls, contains('run'));
      rig.runGate!.complete();
      await container
          .read(endOfNightCalibrationCoordinatorProvider)
          .nightSettled(1);
      expect(rig.calls, containsAllInOrder(['run', 'warmUp']));
      expect(
        container.read(endOfNightCalibrationProvider).report?.reason,
        EonEndReason.dawn.description,
      );
    });

    test(
      'a fired dawn park that did not park must not start calibration',
      () async {
        await enable(true);
        await recordRunFrame(10, FrameType.light);
        container
            .read(runRecordProvider.notifier)
            .setStopEvidence(
              sequenceStopTriggerDecision(
                triggerId: 'dawn_approaching',
                triggerName: 'Dawn Approaching',
                action: SequencerTriggerAction.parkAndAbort,
                nightEnd: SequencerNightEnd.dawn,
              ),
            );
        container.read(mountStateProvider.notifier).setConnecting('mount');
        when(() => backend.getMountStatus('mount')).thenAnswer(
          (_) async =>
              MountStatus.fromJson({'connected': true, 'parked': false}),
        );
        finishRun(1, 10, SequenceRunStatus.failed);
        await settle();
        expect(rig.calls, isEmpty);
      },
    );

    test('the night settles only after the calibration it started', () async {
      await enable(true);
      await recordRunFrame(11, FrameType.light);
      final coordinator = container.read(
        endOfNightCalibrationCoordinatorProvider,
      );
      finishRun(1, 11, SequenceRunStatus.completed);
      expect(await coordinator.runEnded(1), EonEndReason.targetsComplete);
      var settled = false;
      unawaited(coordinator.nightSettled(1).then((_) => settled = true));
      await settle();
      expect(rig.calls, contains('run'));
      expect(settled, isFalse, reason: 'the calibration run is still going');
      rig.runGate!.complete();
      await settle();
      expect(settled, isTrue);
    });

    test('an operator stop settles at once as not ending the night', () async {
      await enable(true);
      await recordRunFrame(12, FrameType.light);
      container
          .read(runRecordProvider.notifier)
          .setStopEvidence(
            const SequenceStopDecision(SequenceStopAuthor.operatorPress),
          );
      final coordinator = container.read(
        endOfNightCalibrationCoordinatorProvider,
      );
      finishRun(1, 12, SequenceRunStatus.stopped);
      expect(await coordinator.runEnded(1), isNull);
      await coordinator.nightSettled(1);
      expect(rig.calls, isEmpty);
    });

    test('a run that deferred its warm-up hands it to the step', () async {
      await enable(true);
      await recordRunFrame(13, FrameType.light);
      container.read(shutdownWarmUpDeferredProvider.notifier).state = true;
      final coordinator = container.read(
        endOfNightCalibrationCoordinatorProvider,
      );
      finishRun(1, 13, SequenceRunStatus.completed);
      await settle();
      rig.runGate!.complete();
      await coordinator.nightSettled(1);
      expect(rig.calls, containsAllInOrder(['run', 'warmUp']));
      expect(container.read(shutdownWarmUpDeferredProvider), isFalse);
    });

    test('a deferred warm-up happens when the step cannot run', () async {
      await enable(true);
      // No light frames: the step does not start.
      await recordRunFrame(14, FrameType.dark);
      container.read(shutdownWarmUpDeferredProvider.notifier).state = true;
      final coordinator = container.read(
        endOfNightCalibrationCoordinatorProvider,
      );
      finishRun(1, 14, SequenceRunStatus.completed);
      await coordinator.nightSettled(1);
      expect(rig.calls, isNot(contains('run')));
      expect(rig.calls, contains('warmUp'));
    });

    // 2026-11-17 IC 405: a run that did not end the night (a failure, a
    // weather end) left its deferred Warm camera to a calibration that never
    // started, and the cooler stayed at -10 until warmed by hand.
    test(
      'a deferred warm-up happens when the run did not end the night',
      () async {
        await enable(true);
        await recordRunFrame(16, FrameType.light);
        container.read(shutdownWarmUpDeferredProvider.notifier).state = true;
        final coordinator = container.read(
          endOfNightCalibrationCoordinatorProvider,
        );
        finishRun(1, 16, SequenceRunStatus.failed);
        expect(await coordinator.runEnded(1), isNull);
        await coordinator.nightSettled(1);
        expect(rig.calls, isNot(contains('run')));
        expect(rig.calls, contains('warmUp'));
      },
    );

    test(
      'an operator stop leaves a deferred warm-up to the operator',
      () async {
        await enable(true);
        await recordRunFrame(17, FrameType.light);
        container.read(shutdownWarmUpDeferredProvider.notifier).state = true;
        container
            .read(runRecordProvider.notifier)
            .setStopEvidence(
              const SequenceStopDecision(SequenceStopAuthor.operatorPress),
            );
        final coordinator = container.read(
          endOfNightCalibrationCoordinatorProvider,
        );
        finishRun(1, 17, SequenceRunStatus.stopped);
        await coordinator.nightSettled(1);
        expect(rig.calls, isEmpty);
      },
    );

    test('a manual run after an operator stop queues the night', () async {
      await enable(true);
      await recordRunFrame(15, FrameType.light);
      container
          .read(runRecordProvider.notifier)
          .setStopEvidence(
            const SequenceStopDecision(SequenceStopAuthor.operatorPress),
          );
      final coordinator = container.read(
        endOfNightCalibrationCoordinatorProvider,
      );
      container
          .read(runRecordProvider.notifier)
          .publishTerminal(
            const SequenceTerminalRunResult(
              generation: 1,
              outcome: SequenceExecutionState.idle,
              runStatus: SequenceRunStatus.stopped,
              runId: 15,
              dbSessionId: 40,
            ),
          );
      await coordinator.nightSettled(1);
      expect(container.read(nightIntegrationRequestProvider), isNull);

      rig.runGate!.complete();
      await coordinator.runNow();
      expect(container.read(nightIntegrationRequestProvider)?.sessionId, 40);

      // The night is handed over once.
      await coordinator.runNow();
      expect(container.read(nightIntegrationRequestProvider)?.generation, 1);
    });

    test('another feature ending the night starts it', () async {
      await enable(true);
      final started = await container
          .read(endOfNightCalibrationCoordinatorProvider)
          .imagingEnded(EonEndReason.obstruction);
      await settle();
      expect(started, isTrue);
      expect(rig.calls, contains('run'));
    });
  });
}
