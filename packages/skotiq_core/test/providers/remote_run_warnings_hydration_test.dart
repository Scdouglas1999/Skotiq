// A client linked to the host never showed
// why guiding was stopped. The host's /api/sequencer/status carried
// guidingStopReason "tracking_limit_hold" and /api/phd2/status its
// stopReason, but the client set its stop reason only from live StopReason
// events, so a client that joined later read "Guider needs a look, not
// looping" with no reason. The run's warnings reach the live stats on the
// host's run-record channel; this pins that too.

import 'dart:async';
import 'dart:io' show SocketException;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/in_memory_database.dart';
import 'package:skotiq_core/utils.dart';
import '../harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

const _warnings = <String>[
  'Mount tracking stopped 33 min before the meridian on the west side of '
      'the pier, read as the mount\'s own tracking limit.',
  'The mount did not flip early.',
];

SequencerStatus _pausedStatus({
  String? guidingStopReason = 'tracking_limit_hold',
}) => SequencerStatus(
  state: 'paused',
  progress: 0.275,
  message: 'Meridian flip failed.',
  guidingStopReason: guidingStopReason,
  runVitals: SequencerRunVitals(
    startTime: DateTime(2026, 11, 3, 20, 21),
    framesCaptured: 11,
    framesRejected: 1,
    integrationSecs: 600,
    triggerFires: 2,
    autofocusRuns: 1,
    meridianFlips: 0,
    ditherCount: 3,
    warningMessages: _warnings,
  ),
);

Future<ProviderContainer> _hydrate(
  SequencerStatus status, {
  String? guiderStopReason,
  bool guiderConnected = true,
  bool guiderChannel = true,
}) async {
  final events = StreamController<SkotiqEvent>.broadcast();
  final backend = _MockNetworkBackend();
  when(
    () => backend.connectionState,
  ).thenReturn(BackendConnectionState.connected);
  when(() => backend.isAuthTokenRejected).thenReturn(false);
  when(() => backend.eventStream).thenAnswer((_) => events.stream);
  when(() => backend.sequencerGetStatus()).thenAnswer((_) async => status);
  var revision = 0;
  when(() => backend.host.runtimeMirror.getHostRuntimeState()).thenAnswer(
    (_) async => [
      if (guiderChannel)
        HostRuntimeUpdate(
          channel: 'guiderStatus',
          revision: ++revision,
          value: guiderConnected
              ? {
                  'deviceId': 'phd2_guider',
                  'state': 'stopped',
                  'stopReason': guiderStopReason,
                }
              : null,
        ),
      // The run's vitals as the host's run-record channel carries them.
      HostRuntimeUpdate(
        channel: runRecordChannelKey,
        revision: 1,
        value: const RunRecordChannel().encode((
          terminal: null,
          imagingRun: null,
          lastEnded: null,
          lastEndedPlanLoaded: false,
          restoredCheckpoint: null,
          stopEvidence: null,
          runStartedAt: null,
          stats: status.runVitals == null
              ? null
              : SequenceRunStats.fromRemoteVitals(status.runVitals!),
        )),
      ),
    ],
  );

  final container = ProviderContainer(
    overrides: [
      inMemoryDatabaseOverride(),
      backendProvider.overrideWith(
        (ref) => _FixedBackendNotifier(ref, backend),
      ),
      loggingServiceProvider.overrideWithValue(LoggingService()),
    ],
  );
  addTearDown(() async {
    await events.close();
    container.dispose();
  });
  container.read(remoteSessionSyncProvider);
  await pumpEventQueue();
  return container;
}

void main() {
  setUpAll(() {
    registerFallbackValue(const Stream<SkotiqEvent>.empty());
  });

  test('the host run status sets why guiding is stopped', () async {
    // The host's guider channel has not reached this client yet.
    final container = await _hydrate(_pausedStatus(), guiderChannel: false);

    expect(container.read(guidingStopReasonProvider), 'tracking_limit_hold');
  });

  test(
    "the host guider's status clears the reason once guiding runs again",
    () async {
      final container = await _hydrate(_pausedStatus(guidingStopReason: null));
      container.read(guidingStopReasonProvider.notifier).state = 'autofocus';

      await hydrateRemoteSessionState(
        container,
        container.read(backendProvider) as NetworkBackend,
      );

      expect(container.read(guidingStopReasonProvider), isNull);
    },
  );

  test(
    'a host run status with no reason leaves the one the guider gave',
    () async {
      final container = await _hydrate(
        _pausedStatus(guidingStopReason: null),
        guiderStopReason: 'run_failed',
      );
      expect(container.read(guidingStopReasonProvider), 'run_failed');

      // The next re-read gets the run status but not the guider's.
      final backend = container.read(backendProvider) as NetworkBackend;
      when(
        () => backend.remoteHost!.runtimeMirror.getHostRuntimeState(),
      ).thenThrow(const SocketException('unreachable'));
      await hydrateRemoteSessionState(container, backend);

      expect(container.read(guidingStopReasonProvider), 'run_failed');
    },
  );

  test("the guider's own status gives the reason too", () async {
    final container = await _hydrate(
      _pausedStatus(guidingStopReason: null),
      guiderStopReason: 'meridian_flip',
    );

    expect(container.read(guidingStopReasonProvider), 'meridian_flip');
  });

  test("the host run's warnings reach the client's live run stats", () async {
    final container = await _hydrate(_pausedStatus());

    expect(
      container.read(liveSequenceStatsProvider)?.warningMessages,
      _warnings,
    );
  });

  test('the wire reading of the status keeps the reason', () {
    final withReason = SequencerStatus.fromJson(<String, dynamic>{
      'state': 'paused',
      'progress': 0.2,
      'guidingStopReason': 'tracking_limit_hold',
    });
    expect(withReason.guidingStopReason, 'tracking_limit_hold');

    final guiding = SequencerStatus.fromJson(<String, dynamic>{
      'state': 'running',
      'progress': 0.2,
      'guidingStopReason': null,
    });
    expect(guiding.guidingStopReason, isNull);
  });
}
