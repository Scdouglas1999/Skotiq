// What a mount card shows of a meridian flip, on the host and on a linked
// client, after each thing that moves a flip along: the native flip steps,
// the flip monitor's own start and outcome, and a mount that disconnects.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/in_memory_database.dart';
import '../harness/sequencer_wire.dart';
import 'runtime_mirror/mirror_link.dart';

class _Backend extends BackendNotifier {
  _Backend(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _Mount extends MountStateNotifier {
  _Mount(super.ref);

  void put(MountState next) => state = next;
}

const _tracking = MountState(
  connectionState: DeviceConnectionState.connected,
  deviceId: 'mount-1',
  isTracking: true,
  isParked: false,
  ra: 7.5,
  dec: -20,
);

String _shown(ProviderContainer c) => [
  c.read(flipExecutionStateProvider).name,
  c.read(flipCurrentAttemptProvider),
  c.read(flipCurrentStepProvider)?.name,
  c.read(flipProgressProvider),
  c.read(flipLastErrorProvider),
].join(' | ');

void main() {
  late MockHostBackend backend;
  late StreamController<SkotiqEvent> events;
  late ProviderContainer host;
  late _Mount mount;
  late Completer<void> flipRun;

  setUp(() {
    backend = MockHostBackend();
    events = StreamController<SkotiqEvent>.broadcast();
    addTearDown(events.close);
    when(() => backend.eventStream).thenAnswer((_) => events.stream);
    when(
      () => backend.performMeridianFlip(
        mountId: any(named: 'mountId'),
        cameraId: any(named: 'cameraId'),
        focuserId: any(named: 'focuserId'),
        coverCalibratorId: any(named: 'coverCalibratorId'),
        targetName: any(named: 'targetName'),
        targetRaHours: any(named: 'targetRaHours'),
        targetDecDegrees: any(named: 'targetDecDegrees'),
        pauseGuiding: any(named: 'pauseGuiding'),
        autoCenter: any(named: 'autoCenter'),
        refocusAfter: any(named: 'refocusAfter'),
        resumeGuiding: any(named: 'resumeGuiding'),
        settleTimeSecs: any(named: 'settleTimeSecs'),
      ),
    ).thenAnswer((_) => flipRun.future);
    host = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _Backend(ref, backend)),
        mountStateProvider.overrideWith((ref) => mount = _Mount(ref)),
      ],
    );
    addTearDown(host.dispose);
    host.read(hostRuntimeMirrorProvider);
    host.read(meridianFlipDisconnectGuardProvider);
    mount.put(_tracking);
  });

  /// Feed [steps] in order; after each, what the host shows and what a
  /// client linked to it then shows.
  Future<List<String>> run(List<Object> steps) async {
    final rows = <String>[];
    final client = mirrorClient(host);
    for (final step in steps) {
      switch (step) {
        case final bridge.FlipReport report:
          events.add(flipStepEvent(report));
          await Future<void>.delayed(Duration.zero);
        case final Future<void> Function() action:
          await action();
      }
      // The channel publishes at most every 500 ms.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await hydrateHostRuntimeState(client.container, client.backend);
      rows.add('${_shown(host)}  ->  ${_shown(client.container)}');
    }
    return rows;
  }

  final monitor = meridianFlipStandaloneMonitorProvider.notifier;

  const starting = bridge.FlipReport.starting(
    targetName: 'M31',
    fromPierSide: bridge.PierSide.east,
    hourAngle: 0.25,
  );
  const slewing = bridge.FlipReport.stepStarted(
    step: 'SlewingToTarget',
    stepIndex: 2,
    totalSteps: 9,
  );
  const progress40 = bridge.FlipReport.progress(percent: 40);

  test('a full flip with one retry', () async {
    expect(
      await run([
        starting,
        slewing,
        progress40,
        const bridge.FlipReport.stepCompleted(step: 'SlewingToTarget'),
        const bridge.FlipReport.retryScheduled(
          attempt: 1,
          maxAttempts: 3,
          delaySecs: 5.0,
        ),
        const bridge.FlipReport.stepStarted(
          step: 'VerifyingPierSide',
          stepIndex: 3,
          totalSteps: 9,
        ),
        const bridge.FlipReport.progress(percent: 140),
        const bridge.FlipReport.completed(
          newPierSide: bridge.PierSide.west,
          durationSecs: 185.0,
        ),
      ]),
      [
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'retrying | 2 | slewingToTarget | 0 | null  ->  retrying | 2 | slewingToTarget | 0 | null',
        'executing | 2 | verifyingPierSide | 0 | null  ->  executing | 2 | verifyingPierSide | 0 | null',
        'executing | 2 | verifyingPierSide | 100 | null  ->  executing | 2 | verifyingPierSide | 100 | null',
        'completed | 2 | null | 100 | null  ->  completed | 2 | null | 100 | null',
      ],
    );
  });

  test('a flip that fails before it starts', () async {
    expect(
      await run([
        starting,
        progress40,
        const bridge.FlipReport.completed(
          newPierSide: bridge.PierSide.west,
          durationSecs: 185.0,
        ),
        const bridge.FlipReport.failed(
          error: 'retry delays missing',
          actionTaken: 'parked',
        ),
        const bridge.FlipReport.aborted(reason: 'a sequence owns the mount'),
      ]),
      [
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | null | 40 | null  ->  executing | 1 | null | 40 | null',
        'completed | 1 | null | 100 | null  ->  completed | 1 | null | 100 | null',
        'failed | 0 | null | 0 | retry delays missing  ->  failed | 0 | null | 0 | retry delays missing',
        'aborted | 0 | null | 0 | a sequence owns the mount  ->  aborted | 0 | null | 0 | a sequence owns the mount',
      ],
    );
  });

  test('a flip that fails mid-way', () async {
    expect(
      await run([
        starting,
        slewing,
        progress40,
        const bridge.FlipReport.stepFailed(
          step: 'SlewingToTarget',
          error: 'slew timed out',
        ),
        const bridge.FlipReport.failed(
          error: 'pier side did not change',
          actionTaken: 'parked',
        ),
      ]),
      [
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'executing | 1 | slewingToTarget | 40 | slew timed out  ->  executing | 1 | slewingToTarget | 40 | slew timed out',
        'failed | 1 | slewingToTarget | 40 | pier side did not change  ->  failed | 1 | slewingToTarget | 40 | pier side did not change',
      ],
    );
  });

  test('the mount disconnects mid-flip', () async {
    expect(
      await run([
        starting,
        slewing,
        progress40,
        () async => mount.put(const MountState()),
      ]),
      [
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'aborted | 1 | slewingToTarget | 40 | Meridian flip aborted: mount disconnected  ->  aborted | 1 | slewingToTarget | 40 | Meridian flip aborted: mount disconnected',
      ],
    );
  });

  test('a manual flip from the monitor: refused, run, failed', () async {
    await host.read(globalMeridianFlipSettingsProvider.notifier).ensureLoaded();
    await host
        .read(globalMeridianFlipSettingsProvider.notifier)
        .setPushNotificationOnFlip(false);
    late Future<bool> flip;
    expect(
      await run([
        starting,
        slewing,
        progress40,
        // Refused while one is under way: only the error changes.
        () => host.read(monitor).executeNow(),
        const bridge.FlipReport.completed(
          newPierSide: bridge.PierSide.west,
          durationSecs: 185.0,
        ),
        () async => mount.put(_tracking.copyWith(isParked: true)),
        () => host.read(monitor).executeNow(),
        () async => mount.put(_tracking),
        () async {
          flipRun = Completer<void>();
          flip = host.read(monitor).executeNow();
        },
        slewing,
        progress40,
        () async {
          flipRun.complete();
          await flip;
        },
        () async {
          flipRun = Completer<void>();
          flip = host.read(monitor).executeNow();
        },
        slewing,
        () async {
          flipRun.completeError(StateError('mount refused the slew'));
          await flip;
        },
      ]),
      [
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'executing | 1 | slewingToTarget | 40 | A meridian flip is already in progress  ->  executing | 1 | slewingToTarget | 40 | A meridian flip is already in progress',
        'completed | 1 | null | 100 | null  ->  completed | 1 | null | 100 | null',
        'completed | 1 | null | 100 | null  ->  completed | 1 | null | 100 | null',
        'completed | 1 | null | 100 | Unpark the mount before flipping manually  ->  completed | 1 | null | 100 | Unpark the mount before flipping manually',
        'completed | 1 | null | 100 | Unpark the mount before flipping manually  ->  completed | 1 | null | 100 | Unpark the mount before flipping manually',
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'executing | 1 | slewingToTarget | 40 | null  ->  executing | 1 | slewingToTarget | 40 | null',
        'completed | 1 | slewingToTarget | 100 | null  ->  completed | 1 | slewingToTarget | 100 | null',
        'executing | 1 | null | 0 | null  ->  executing | 1 | null | 0 | null',
        'executing | 1 | slewingToTarget | 0 | null  ->  executing | 1 | slewingToTarget | 0 | null',
        'failed | 1 | slewingToTarget | 0 | Bad state: mount refused the slew  ->  failed | 1 | slewingToTarget | 0 | Bad state: mount refused the slew',
      ],
    );
  });
}
