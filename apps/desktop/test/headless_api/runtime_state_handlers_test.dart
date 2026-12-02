import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_app/services/night_session/night_guide_samples.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_app/services/night_session/night_history_sync.dart';
import 'package:skotiq_app/services/night_session/night_recent_solves.dart';
import 'package:skotiq_app/services/night_session/night_session_events.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api/handlers/runtime_state_handlers.dart';
import 'package:skotiq_desktop/headless_api/night_event_log.dart';
import 'package:skotiq_desktop/headless_api/validation.dart';

import 'handler_test_helpers.dart';

class _MockFfiBackend extends Mock implements FfiBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

Request _post(Map<String, dynamic> body) => Request(
  'POST',
  Uri.parse('http://localhost/api/runtime/state'),
  body: jsonEncode(body),
  headers: {'content-type': 'application/json'},
);

/// [payload] as the host's own event stream carries it.
SkotiqEvent _wire(bridge.EventPayload payload, int at) => wireEventFromTyped(
  bridge.SkotiqEvent(
    eventId: BigInt.from(at),
    timestamp: at,
    severity: bridge.EventSeverity.info,
    category: switch (payload) {
      bridge.EventPayload_Imaging() => bridge.EventCategory.imaging,
      bridge.EventPayload_Guiding() => bridge.EventCategory.guiding,
      _ => bridge.EventCategory.sequencer,
    },
    payload: payload,
  ),
);

void main() {
  late ProviderContainer container;
  late List<SkotiqEvent> broadcast;
  late RuntimeStateHandlers handlers;
  late NightEventLog nightEvents;

  setUp(() {
    final backend = _MockFfiBackend();
    when(
      () => backend.eventStream,
    ).thenAnswer((_) => const Stream<SkotiqEvent>.empty());
    container = createHeadlessTestContainer(
      overrides: [
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, backend),
        ),
      ],
    );
    // Registered after the database's close, so the container (whose
    // channels hold database watches) is disposed first.
    addTearDown(container.dispose);
    broadcast = <SkotiqEvent>[];
    container.read(hostMutationEventHubProvider).wsBroadcast = broadcast.add;
    nightEvents = NightEventLog();
    handlers = RuntimeStateHandlers(container, nightEvents: nightEvents);
  });

  test('GET serves the latest value of every channel', () async {
    final response = await handlers.handleGetState(
      Request('GET', Uri.parse('http://localhost/api/runtime/state')),
    );
    container
        .read(lastCenteringResultProvider.notifier)
        .state = CenteringResult.success(
      finalOffsetArcsec: 9,
      iterations: 2,
      iterationHistory: const [],
    );
    final after = await handlers.handleGetState(
      Request('GET', Uri.parse('http://localhost/api/runtime/state')),
    );

    expect(response.statusCode, 200);
    final updates = (jsonDecode(await after.readAsString())['updates'] as List)
        .cast<Map<String, dynamic>>();
    final centering = updates.singleWhere(
      (u) => u['channel'] == 'centeringResult',
    );
    expect(centering['value']['finalOffsetArcsec'], 9.0);
    expect(
      updates.map((u) => u['channel']),
      containsAll(['plateSolve', 'currentFrame', 'sequenceRun']),
    );
  });

  test('POST applies a client report to the host and rebroadcasts it under '
      'the reporter', () async {
    final response = await handlers.handleReport(
      _post({
        'channel': 'centeringResult',
        'origin': 'linux-client',
        'value': CenteringResult.failure(
          errorMessage: 'gave up',
          iterations: 5,
          iterationHistory: const [],
        ).toJson(),
      }),
    );

    expect(response.statusCode, 200);
    final result = container.read(lastCenteringResultProvider);
    expect(result?.success, isFalse);
    expect(result?.errorMessage, 'gave up');
    final sent = broadcast
        .where((e) => e.eventType == hostRuntimeStateEventType)
        .map((e) => HostRuntimeUpdate.fromJson(e.data)!)
        .where((u) => u.channel == 'centeringResult' && u.value != null);
    expect(sent.single.origin, 'linux-client');
  });

  test('a refused report body names what it refuses', () async {
    final cases = <(Map<String, Object?>, Object?)>[
      ({'origin': 3}, badField('channel', 'string')),
      ({'channel': 'x', 'origin': 3}, badField('origin', 'string')),
      (
        {'channel': 'x', 'origin': 'o', 'value': 3},
        badRequest({
          'error': 'invalid_request',
          'code': 'invalid_request',
          'message': 'value must be an object or null',
        }),
      ),
    ];
    for (final (body, answer) in cases) {
      expect(
        await refusalOf(handlers.handleReport(_post(body))),
        answer,
        reason: '$body',
      );
    }
  });

  test('POST refuses a channel only the host produces', () async {
    expect(
      () => handlers.handleReport(
        _post({
          'channel': 'plateSolve',
          'origin': 'linux-client',
          'value': {'isSolving': true},
        }),
      ),
      throwsA(isA<HandlerFailure>().having((f) => f.statusCode, 'status', 404)),
    );
  });

  test('recent events leave out telemetry and sync envelopes', () async {
    [
      _wire(
        const bridge.EventPayload.sequencer(
          bridge.SequencerEvent.started(
            sequenceName: 'M31',
            calibrationOnly: false,
          ),
        ),
        1,
      ),
      _wire(
        const bridge.EventPayload.imaging(
          bridge.ImagingEvent.exposureProgress(
            progress: 0.5,
            remainingSecs: 30,
          ),
        ),
        2,
      ),
      const HostRuntimeUpdate(channel: 'plateSolve', revision: 3).toEvent(),
      _wire(
        const bridge.EventPayload.sequencer(
          bridge.SequencerEvent.nodeCompleted(nodeId: 'n1', status: 'success'),
        ),
        4,
      ),
    ].forEach(nightEvents.append);

    final response = await handlers.handleRecentEvents(
      Request('GET', Uri.parse('http://localhost/api/runtime/recent-events')),
    );

    final events = (jsonDecode(await response.readAsString())['events'] as List)
        .cast<Map<String, dynamic>>();
    expect(events.map((e) => e['eventType']), ['Started', 'NodeCompleted']);
  });

  // SY-15: a client's backfilled log stopped at "Sequence stopped" while the
  // host's went on to the integration steps after it.
  test(
    'recent events keep the newest integration progress of each phase',
    () async {
      SkotiqEvent event(String type, int at, [Map<String, dynamic>? data]) =>
          SkotiqEvent(
            timestamp: at,
            severity: EventSeverity.info,
            category: EventCategory.imaging,
            eventType: type,
            data: data ?? const {},
          );
      [
        event('Stopped', 1),
        event('IntegrationProgress', 2, {
          'phase': 'registering',
          'fraction': .2,
        }),
        event('IntegrationProgress', 3, {
          'phase': 'registering',
          'fraction': .9,
        }),
        event('IntegrationProgress', 4, {
          'phase': 'integrating',
          'fraction': .5,
        }),
        event('IntegrationProgress', 5, {'phase': 'done', 'fraction': 1.0}),
      ].forEach(nightEvents.append);

      final response = await handlers.handleRecentEvents(
        Request('GET', Uri.parse('http://localhost/api/runtime/recent-events')),
      );

      final events =
          (jsonDecode(await response.readAsString())['events'] as List)
              .cast<Map<String, dynamic>>();
      expect(events.map((e) => e['timestamp']), [1, 3, 4, 5]);
    },
  );

  // A client linking at midnight did not see that the focuser failed to
  // connect at start-up: hours of guide steps had pushed it out of the
  // replay buffer the log was seeded from.
  test('a start-up failure outlasts a night of telemetry', () async {
    nightEvents.append(
      const SkotiqEvent(
        timestamp: 1,
        severity: EventSeverity.error,
        category: EventCategory.equipment,
        eventType: 'Error',
        data: {'device_type': 'Focuser', 'message': 'unplugged'},
      ),
    );
    for (var at = 2; at < 20000; at++) {
      nightEvents.append(
        _wire(
          const bridge.EventPayload.guiding(
            bridge.GuidingEvent.correction(
              ra: 0.2,
              dec: -0.1,
              raRaw: 0.2,
              decRaw: -0.1,
            ),
          ),
          at,
        ),
      );
    }

    final response = await handlers.handleRecentEvents(
      Request('GET', Uri.parse('http://localhost/api/runtime/recent-events')),
    );

    final events = (jsonDecode(await response.readAsString())['events'] as List)
        .cast<Map<String, dynamic>>();
    expect(events.map((e) => e['eventType']), ['Error']);
  });

  test('night history serves what this host gathered tonight', () async {
    final at = DateTime(2026, 11, 3, 18, 22);
    container
        .read(nightGuideSamplesProvider.notifier)
        .add(NightGuideSample(at, 0.4, -0.3));

    final response = await handlers.handleNightHistory(
      Request('GET', Uri.parse('http://localhost/api/runtime/night-history')),
    );

    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    final history = NightHistory.fromJson(body);
    expect(history.guideSamples.single.t, at);
    expect(history.guideSamples.single.decPx, -0.3);
    expect(history.events.autofocusRuns, isEmpty);
    expect(history.solves, isEmpty);
  });

  // The night-history body clients read (`/api/runtime/night-history`); a
  // client of the same release decodes it with NightHistory.fromJson.
  test('the night-history body keeps its shape', () {
    final t = DateTime.utc(2026, 11, 3, 18, 22);
    final ms = t.millisecondsSinceEpoch;
    final body = encodeNightHistory(
      guideSamples: [NightGuideSample(t, 0.4, -0.3)],
      events: NightSessionEvents(
        autofocusRuns: [
          NightAutofocusRun(
            at: t,
            position: 6620,
            hfr: 2.94,
            duration: const Duration(seconds: 95),
          ),
        ],
        dithers: [NightDither(at: t, pixels: 5.0)],
        flips: [t],
        starLost: [t],
      ),
      solves: [
        NightSolveRecord(
          at: t,
          kind: NightSolveKind.center,
          success: true,
          raDegrees: 83.8,
          decDegrees: -5.4,
          offsetArcsec: 12.5,
          iterations: 2,
          duration: const Duration(seconds: 40),
          byRun: true,
        ),
      ],
      cooler: [
        TemperaturePoint(
          temperature: -10.0,
          targetTemp: -10.0,
          coolerPower: 42.0,
          time: t,
        ),
      ],
    );
    expect(
      jsonEncode(body),
      '{"guideSamples":[[$ms,0.4,-0.3]],'
      '"autofocusRuns":[{"at":$ms,"position":6620,"hfr":2.94,"durationMs":95000}],'
      '"dithers":[{"at":$ms,"pixels":5.0}],'
      '"flips":[$ms],"starLost":[$ms],'
      '"cooler":[[$ms,-10.0,-10.0,42.0]],'
      '"solves":[{"at":$ms,"kind":"center","success":true,"raDegrees":83.8,'
      '"decDegrees":-5.4,"offsetArcsec":12.5,"iterations":2,'
      '"durationMs":40000,"byRun":true}]}',
    );
  });

  test(
    'a loop request without settings is refused before anything runs',
    () async {
      await expectLater(
        handlers.handleStartManualLoop(_post({'saveFrames': false})),
        throwsA(
          isA<HandlerFailure>().having((f) => f.statusCode, 'status', 400),
        ),
      );
      expect(container.read(manualLoopStatusProvider).looping, isFalse);
    },
  );

  test('stop answers even when nothing is looping', () async {
    final response = await handlers.handleStopManualLoop(_post(const {}));
    expect(response.statusCode, 200);
    expect(container.read(manualLoopStatusProvider).looping, isFalse);
  });
}
