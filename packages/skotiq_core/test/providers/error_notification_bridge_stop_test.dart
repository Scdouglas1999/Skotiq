// PRODUCER 4 of the stop pipeline.
//
// Without the cancellation check here, one operator Stop raises TWO toasts: the
// info "Sequence stopped / Sequence stopped by request at 01:54." AND a RED
// "Sequence Error / Sequence cancelled" beside it.
//
// `errorNotificationBridgeProvider` (providers/event_provider.dart) forwards
// EVERY error-severity backend event straight to `uiNotificationProvider`
// under the event's display title. It never goes through the NotificationRouter, so
// neither the router's classification nor its content dedupe can reach it —
// the check has to be asked for here, as the other producers ask it.
//
// The counter-input is the REAL wire shape, taken from the event codec
// (`skotiq_bridge` `encodeSequencerEventError`: `SequencerEvent_Error` maps to
// eventType 'Error' with `{'message': …}`) at the severity the bridge stamps
// (`bridge/src/api/sequencer/event_bridge.rs:374` — `EventSeverity::Error`).
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/backend/bridge_event_codec.dart'
    show typedEventFromWire;
import 'package:skotiq_bridge/skotiq_bridge.dart' as sk;

class _MockFfiBackend extends Mock implements FfiBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }

  /// What connecting to a remote host does: the app's backend is replaced.
  void swapTo(SkotiqBackend backend) => state = backend;
}

/// A sequencer `Error` of [kind]; by default the event the native executor's
/// cancelled arm produces.
SkotiqEvent _sequencerError(String message, {String kind = 'cancelled'}) =>
    SkotiqEvent(
      timestamp: DateTime.now().millisecondsSinceEpoch,
      severity: EventSeverity.error,
      category: EventCategory.sequencer,
      eventType: 'Error',
      data: {'message': message, 'kind': kind},
    );

Future<(ProviderContainer, StreamController<SkotiqEvent>)> _bridge() async {
  final backend = _MockFfiBackend();
  final controller = StreamController<SkotiqEvent>.broadcast();
  when(() => backend.eventStream).thenAnswer((_) => controller.stream);
  final container = ProviderContainer(
    overrides: [
      backendProvider.overrideWith(
        (ref) => _FixedBackendNotifier(ref, backend),
      ),
    ],
  );
  // The bridge is a side-effecting Provider<void>; the shell watches it.
  container.read(errorNotificationBridgeProvider);
  return (container, controller);
}

void main() {
  test(
    'a failed exposure is the router\'s to tell, not a second toast here',
    () async {
      final (container, controller) = await _bridge();
      addTearDown(container.dispose);
      addTearDown(controller.close);

      controller.add(
        SkotiqEvent(
          timestamp: DateTime.now().millisecondsSinceEpoch,
          severity: EventSeverity.error,
          category: EventCategory.imaging,
          eventType: 'ExposureFailed',
          data: const {'error': 'Failed to download image: USB stall'},
        ),
      );
      await pumpEventQueue();

      expect(container.read(uiNotificationProvider), isEmpty);
    },
  );

  test('an operator Stop raises no red toast from the error bridge', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);

    controller.add(_sequencerError('Sequence cancelled'));
    await pumpEventQueue();

    expect(
      container.read(uiNotificationProvider),
      isEmpty,
      reason:
          'the stop already has its INFO "Sequence stopped" toast; this '
          'producer added a second, RED "Sequence Error / Sequence cancelled" '
          'card beside it',
    );
  });

  // A sequencer fault is the notification router's to tell, once per run and
  // with the reason (run_failure_told_once_test.dart). The EXACT cancellation match that keeps a
  // real fault from being read as a Stop is the classifier's
  // (event_classifier_stop_vs_error_test.dart).
  test('a sequencer fault raises no toast of its own here', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);

    controller.add(
      _sequencerError(
        'Temperature compensation cancelled',
        kind: 'step_failed',
      ),
    );
    controller.add(
      SkotiqEvent(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: EventSeverity.error,
        category: EventCategory.sequencer,
        eventType: 'SequenceFailed',
        data: {'error': 'Sequence failed'},
      ),
    );
    await pumpEventQueue();

    expect(container.read(uiNotificationProvider), isEmpty);
  });

  // The host says what a sequencer error means for the run. A problem the run
  // carried on through is the router's warning; a failed step is told by the
  // run's end; why a run is paused, and an error of an operation started by
  // hand, have no other notice that carries their text.
  SkotiqEvent ofKind(SequencerErrorKind kind, String message) => SkotiqEvent(
    timestamp: DateTime.now().millisecondsSinceEpoch,
    severity: kind.runContinues ? EventSeverity.warning : EventSeverity.error,
    category: EventCategory.sequencer,
    eventType: 'Error',
    data: {
      'message': message,
      kSequencerErrorKindKey: encodeSequencerErrorKind(kind),
    },
  );

  test('only a pause reason and a hand-started operation toast here', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);

    controller
      ..add(ofKind(SequencerErrorKind.stepProblem, 'Dither did not settle'))
      ..add(ofKind(SequencerErrorKind.stepFailed, 'Exposure: disk full'))
      ..add(ofKind(SequencerErrorKind.runHeld, 'DriftLimit recenter failed'))
      ..add(ofKind(SequencerErrorKind.standalone, 'Autofocus frame not saved'));
    await pumpEventQueue();

    expect(
      container
          .read(uiNotificationProvider)
          .map((n) => (n.level, n.title, n.message)),
      [
        (UiNotificationLevel.error, 'Run paused', 'DriftLimit recenter failed'),
        (
          UiNotificationLevel.error,
          'Operation error',
          'Autofocus frame not saved',
        ),
      ],
    );
  });

  // A failed step is announced as `NodeCompleted` at warning severity with no
  // sentence; a toast never names it by its type.
  test('an event without a sentence never toasts its type name', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);

    controller.add(
      SkotiqEvent(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: EventSeverity.warning,
        category: EventCategory.sequencer,
        eventType: 'NodeCompleted',
        data: {'node_id': 'expose-1', 'status': 'failed'},
      ),
    );
    controller.add(
      SkotiqEvent(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: EventSeverity.warning,
        category: EventCategory.sequencer,
        eventType: 'Error',
        data: {
          'message': 'No plate solver: the flip will not re-center',
          'kind': 'advisory',
        },
      ),
    );
    await pumpEventQueue();

    final shown = container.read(uiNotificationProvider);
    expect(shown.map((n) => (n.title, n.message)), [
      ('Sequencer notice', 'No plate solver: the flip will not re-center'),
    ]);
  });

  // Toast-flood fixes: PHD2 emits StarLost per lost frame; a mount heartbeat
  // flap raised several toasts per incident (HeartbeatStatusChanged +
  // the Error event ALSO surfaced by DeviceService via errorService).
  SkotiqEvent guiding(
    String type, {
    EventSeverity severity = EventSeverity.warning,
    String? message,
  }) => SkotiqEvent(
    timestamp: DateTime.now().millisecondsSinceEpoch,
    severity: severity,
    category: EventCategory.guiding,
    eventType: type,
    data: {if (message != null) 'message': message},
  );

  SkotiqEvent equipment(String type, String message, EventSeverity severity) =>
      SkotiqEvent(
        timestamp: DateTime.now().millisecondsSinceEpoch,
        severity: severity,
        category: EventCategory.equipment,
        eventType: type,
        data: {'message': message, 'device_type': 'mount'},
      );

  test(
    'a lost-star episode toasts once; per-frame hunt noise cannot re-arm it',
    () async {
      final (container, controller) = await _bridge();
      addTearDown(container.dispose);
      addTearDown(controller.close);

      controller.add(guiding('StarLost', message: 'Guide star lost'));
      controller.add(guiding('StarLost', message: 'Guide star lost'));
      await pumpEventQueue();

      var shown = container.read(uiNotificationProvider);
      expect(shown.length, 1);
      expect(shown.single.level, UiNotificationLevel.warning);

      // Mid-episode noise: PHD2 auto-reselects then loses the star again,
      // and keeps emitting per-frame events while hunting — the real log
      // alternates StarSelected ↔ StarLost every ~10 s for minutes. None
      // of these end the episode. Fresh messages keep the 30 s content
      // dedupe from masking whether the latch held.
      controller.add(guiding('StarSelected', severity: EventSeverity.info));
      controller.add(guiding('LoopingExposures', severity: EventSeverity.info));
      controller.add(guiding('GuideStep', severity: EventSeverity.info));
      controller.add(
        guiding('StarLost', message: 'Guide star lost (still hunting)'),
      );
      await pumpEventQueue();

      shown = container.read(uiNotificationProvider);
      expect(shown.length, 1);

      // Guiding genuinely recovering (settle → guiding state) ends the
      // episode; the NEXT StarLost is a new episode and earns a toast.
      controller.add(guiding('SettleDone', severity: EventSeverity.info));
      controller.add(guiding('GuidingStarted', severity: EventSeverity.info));
      controller.add(
        guiding('StarLost', message: 'Guide star lost (new episode)'),
      );
      await pumpEventQueue();

      shown = container.read(uiNotificationProvider);
      expect(shown.length, 2);
    },
  );

  test(
    'HeartbeatStatusChanged never toasts (it has no human message)',
    () async {
      final (container, controller) = await _bridge();
      addTearDown(container.dispose);
      addTearDown(controller.close);

      controller.add(
        equipment('HeartbeatStatusChanged', '', EventSeverity.warning),
      );
      controller.add(
        equipment('HeartbeatStatusChanged', '', EventSeverity.error),
      );
      await pumpEventQueue();

      expect(container.read(uiNotificationProvider), isEmpty);
    },
  );

  test('an error-severity equipment Error is told once, by the notification '
      'router', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);
    container.read(notificationRouterProvider);
    container.read(deviceServiceProvider);

    controller.add(
      equipment('Error', 'Device not responding', EventSeverity.error),
    );
    controller.add(
      equipment('Error', 'Device vanished', EventSeverity.critical),
    );
    await pumpEventQueue();

    final shown = container.read(uiNotificationProvider);
    for (final said in ['Device not responding', 'Device vanished']) {
      final told = shown.where((n) => n.message.contains(said)).toList();
      expect(told, hasLength(1), reason: said);
      expect(told.single.title, 'Equipment disconnected');
    }
  });

  // DeviceService is created lazily, by the first thing that reads it, so a
  // phone that only watches a remote host may never have one, and a backend
  // swap leaves the old one subscribed to the old backend. The router runs on
  // every role and follows the backend.
  test('an equipment Error reaches the operator when no DeviceService '
      'is listening', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);
    container.read(notificationRouterProvider);

    controller.add(
      equipment(
        'Error',
        'Device unresponsive after 3 heartbeat failures',
        EventSeverity.error,
      ),
    );
    await pumpEventQueue();

    expect(
      container.read(uiNotificationProvider).map((n) => n.message),
      contains(contains('Device unresponsive after 3 heartbeat failures')),
      reason: 'the mount dropped and nothing told the operator',
    );
  });

  test(
    'an equipment Error from a swapped-in backend still reaches the operator',
    () async {
      final (container, controller) = await _bridge();
      addTearDown(container.dispose);
      addTearDown(controller.close);
      container.read(notificationRouterProvider);
      // The app used a device before connecting to the remote host.
      container.read(deviceServiceProvider);

      final remote = _MockFfiBackend();
      final remoteEvents = StreamController<SkotiqEvent>.broadcast();
      addTearDown(remoteEvents.close);
      when(() => remote.eventStream).thenAnswer((_) => remoteEvents.stream);
      (container.read(backendProvider.notifier) as _FixedBackendNotifier)
          .swapTo(remote);
      container.read(errorNotificationBridgeProvider);
      container.read(notificationRouterProvider);
      await pumpEventQueue();

      remoteEvents.add(
        equipment(
          'Error',
          'Device unresponsive after 3 heartbeat failures',
          EventSeverity.error,
        ),
      );
      await pumpEventQueue();

      expect(
        container.read(uiNotificationProvider).map((n) => n.message),
        contains(contains('Device unresponsive after 3 heartbeat failures')),
      );
    },
  );

  test(
    'warning-severity equipment Error still toasts once (30 s dedupe)',
    () async {
      final (container, controller) = await _bridge();
      addTearDown(container.dispose);
      addTearDown(controller.close);

      controller.add(
        equipment('Error', 'Guide exposure failed', EventSeverity.warning),
      );
      controller.add(
        equipment('Error', 'Guide exposure failed', EventSeverity.warning),
      );
      await pumpEventQueue();

      final shown = container.read(uiNotificationProvider);
      expect(shown.length, 1);
      expect(shown.single.level, UiNotificationLevel.warning);
    },
  );

  test('an equipment warning toast is titled as Tonight titles it', () async {
    final (container, controller) = await _bridge();
    addTearDown(container.dispose);
    addTearDown(controller.close);

    final event = equipment(
      'Error',
      'Camera does not report its pixel size',
      EventSeverity.warning,
    );
    controller.add(event);
    await pumpEventQueue();

    final shown = container.read(uiNotificationProvider).single;
    expect(shown.title, 'Device notice');
    expect(shown.title, sk.skotiqEventDisplayTitle(typedEventFromWire(event)!));
  });
}
