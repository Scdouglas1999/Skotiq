import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/device_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/framing_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/planetarium_handlers.dart';

import 'handler_test_helpers.dart';
import 'package:skotiq_desktop/headless_api/job_manager.dart';
import 'package:skotiq_desktop/headless_api/mount_move.dart';

/// Every route that moves the mount goes through the host's mount commands,
/// which stop the guider first, and answers with what the guider did. A GoTo
/// the guider's silence refused is a 409 `guider_not_answering` until the
/// caller sends `guiderSilentOk`; a park and a home go ahead with a notice.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MoveBackend backend;
  late ProviderContainer container;

  setUp(() {
    backend = _MoveBackend();
    container = ProviderContainer(
      overrides: [
        activeEquipmentProfileProvider.overrideWithValue(null),
        backendProvider.overrideWith(
          (ref) => _TestBackendNotifier(ref, backend),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<(int, Map<String, Object?>)> post(
    Future<Response> Function(Request) handler,
    Map<String, Object?> body,
  ) async {
    final response = await translateHandlerErrors(
      handler(
        Request(
          'POST',
          Uri.parse('http://localhost/api/test'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode(body),
        ),
      ),
    );
    return (
      response.statusCode,
      jsonDecode(await response.readAsString()) as Map<String, Object?>,
    );
  }

  const target = {'ra': 5.5, 'dec': 22.0};
  const mountTarget = {'deviceId': 'sim_mount_1', ...target};

  Map<String, Future<Response> Function(Request)> goToRoutes() => {
    'mount slew': DeviceHandlers(
      container,
      jobManager: JobManager(emitEvent: (_) {}),
    ).handleMountSlew,
    'framing slew': FramingHandlers(
      container,
      jobManager: JobManager(emitEvent: (_) {}),
    ).handleSlewToTarget,
    'planetarium slew': PlanetariumHandlers(container).handleSlewTo,
  };

  test('a GoTo says the guider was stopped for it', () async {
    backend.guider = GuiderForMove.stopped;
    for (final MapEntry(key: name, value: route) in goToRoutes().entries) {
      final (status, body) = await post(route, mountTarget);
      expect(status, 200, reason: name);
      expect(body['guider'], 'stopped', reason: name);
      expect(body.containsKey('notice'), isFalse, reason: name);
    }
    expect(backend.slews, [false, false, false]);
  });

  test('a GoTo with the guider not answering is a typed refusal', () async {
    backend.guider = GuiderForMove.unanswered;
    for (final MapEntry(key: name, value: route) in goToRoutes().entries) {
      final (status, body) = await post(route, mountTarget);
      expect(status, 409, reason: name);
      expect(body['error'], 'guider_not_answering', reason: name);
      expect(body['message'], contains('guiderSilentOk'), reason: name);
    }
  });

  test(
    'a GoTo that accepts a silent guider moves and carries the notice',
    () async {
      backend.guider = GuiderForMove.unanswered;
      for (final MapEntry(key: name, value: route) in goToRoutes().entries) {
        final (status, body) = await post(route, {
          ...mountTarget,
          'guiderSilentOk': true,
        });
        expect(status, 200, reason: name);
        expect(body['guider'], 'not_answering', reason: name);
        expect(body['notice'], contains('did not answer'), reason: name);
      }
      expect(backend.slews, [true, true, true]);
    },
  );

  test('a running run refuses every GoTo route; park still goes', () async {
    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.running);
    for (final MapEntry(key: name, value: route) in goToRoutes().entries) {
      final (status, body) = await post(route, mountTarget);
      expect(status, 409, reason: name);
      expect(body['error'], 'rig_busy', reason: name);
      expect(
        body['message'],
        'A sequence is running. Pause it to slew the mount by hand.',
        reason: name,
      );
    }
    expect(backend.slews, isEmpty);

    final (status, _) = await post(
      DeviceHandlers(
        container,
        jobManager: JobManager(emitEvent: (_) {}),
      ).handleMountPark,
      {'deviceId': 'sim_mount_1'},
    );
    expect(status, 200);
    expect(backend.parks, 1);
  });

  test(
    'a paused run stays held through a GoTo until the mount stops',
    () async {
      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.paused);
      for (final MapEntry(key: name, value: route) in goToRoutes().entries) {
        backend.log.clear();
        backend.slewingReads = 3;
        final (status, _) = await post(route, mountTarget);
        backend.log.add('answered');
        expect(status, 200, reason: name);
        await backend.released.future.timeout(const Duration(seconds: 10));
        backend.released = Completer<void>();
        expect(backend.log, [
          'hold manual slew',
          'slew',
          'answered',
          'status slewing',
          'status slewing',
          'status slewing',
          'status still',
          'status still',
          'release manual slew',
        ], reason: name);
      }
    },
  );

  test('the GoTo hold ends when the mount stops answering', () async {
    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.paused);
    backend.statusFails = true;
    final route = goToRoutes()['mount slew']!;
    final (status, _) = await post(route, mountTarget);
    expect(status, 200);
    await backend.released.future.timeout(const Duration(seconds: 10));
    expect(backend.log.last, 'release manual slew');
  });

  test('a GoTo the guider refuses releases the paused run at once', () async {
    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.paused);
    backend.guider = GuiderForMove.unanswered;
    final (status, _) = await post(goToRoutes()['mount slew']!, mountTarget);
    expect(status, 409);
    expect(backend.log, ['hold manual slew', 'release manual slew']);
  });

  group('the move-axis route', () {
    Future<(int, Map<String, Object?>)> moveAxis(int axis, double rate) => post(
      DeviceHandlers(
        container,
        jobManager: JobManager(emitEvent: (_) {}),
      ).handleMountMoveAxis,
      {'deviceId': 'sim_mount_1', 'axis': axis, 'rate': rate},
    );

    test('a running run refuses a start; a stop always goes', () async {
      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.running);
      final (status, body) = await moveAxis(0, 1.5);
      expect(status, 409);
      expect(body['error'], 'rig_busy');
      expect(
        body['message'],
        'A sequence is running. Pause it to slew the mount by hand.',
      );
      final (stopStatus, _) = await moveAxis(0, 0);
      expect(stopStatus, 200);
      expect(backend.log, ['move 0 0.0']);
    });

    test('a paused run is held until every axis is stopped', () async {
      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.paused);
      await moveAxis(0, 1.5);
      await moveAxis(1, -1);
      await moveAxis(0, 0);
      expect(backend.log.last, 'move 0 0.0');
      await moveAxis(1, 0);
      await pumpEventQueue();
      expect(backend.log, [
        'hold manual slew',
        'move 0 1.5',
        'move 1 -1.0',
        'move 0 0.0',
        'move 1 0.0',
        'release manual slew',
      ]);
    });

    test('a caller that never stops does not hold the run forever', () async {
      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.paused);
      final holds = HostJogHolds(
        container.read,
        bound: const Duration(milliseconds: 50),
      );
      addTearDown(holds.dispose);
      await holds.move('sim_mount_1', 0, 2, () async => backend.log.add('go'));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(backend.log, ['hold manual slew', 'go', 'release manual slew']);
    });
  });

  test('a park and a home go ahead with the guider not answering', () async {
    backend.guider = GuiderForMove.unanswered;
    final device = DeviceHandlers(
      container,
      jobManager: JobManager(emitEvent: (_) {}),
    );
    final routes = {
      'mount park': device.handleMountPark,
      'framing park': FramingHandlers(
        container,
        jobManager: JobManager(emitEvent: (_) {}),
      ).handleParkMount,
      'mount home': device.handleMountHome,
    };
    for (final MapEntry(key: name, value: route) in routes.entries) {
      final (status, body) = await post(route, {'deviceId': 'sim_mount_1'});
      expect(status, 200, reason: name);
      expect(body['guider'], 'not_answering', reason: name);
      expect(body['notice'], contains('did not answer'), reason: name);
    }
    expect(backend.parks, 2);
    expect(backend.homes, 1);
  });
}

/// A host whose guider is in one condition. A GoTo is refused for a silent
/// guider unless the caller accepted it, as the native command does.
class _MoveBackend extends DisconnectedBackend {
  GuiderForMove guider = GuiderForMove.idle;
  final List<bool> slews = [];
  final List<String> log = [];
  int slewingReads = 0;
  bool statusFails = false;
  Completer<void> released = Completer<void>();

  @override
  Future<void> sequencerHoldForAction({String holder = ''}) async =>
      log.add('hold $holder');

  @override
  Future<bool> sequencerReleaseActionHold({String holder = ''}) async {
    log.add('release $holder');
    if (!released.isCompleted) released.complete();
    return false;
  }

  int parks = 0;
  int homes = 0;

  @override
  Future<List<DeviceInfo>> getConnectedDevices() async => const [
    DeviceInfo(
      id: 'sim_mount_1',
      name: 'Simulated Mount',
      deviceType: DeviceType.mount,
      driverType: DriverType.simulator,
      description: '',
      driverVersion: '',
    ),
  ];

  @override
  Future<MountCapabilities?> getMountCapabilities(String deviceId) async =>
      const MountCapabilities(canFindHome: true, canPark: true);

  @override
  Future<void> mountMoveAxis(
    String deviceId,
    int axis,
    double rate, {
    int? rateIndex,
  }) async => log.add('move $axis $rate');

  @override
  Future<MountStatus> getMountStatus(String deviceId) async {
    if (statusFails) throw StateError('no answer');
    final slewing = slewingReads > 0;
    if (slewing) slewingReads--;
    log.add(slewing ? 'status slewing' : 'status still');
    return MountStatus(
      connected: true,
      tracking: true,
      slewing: slewing,
      parked: false,
      atHome: false,
      sideOfPier: PierSide.west,
      rightAscension: 5.5,
      declination: 22.0,
      trackingRate: TrackingRate.sidereal,
      canPark: true,
      canSlew: true,
      canSync: true,
      canPulseGuide: true,
      canSetTrackingRate: true,
    );
  }

  @override
  Future<GuiderForMove> mountSlewToCoordinates(
    String deviceId,
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  }) async {
    if (guider == GuiderForMove.unanswered && !guiderSilentOk) {
      throw const GuiderNotAnsweringException('PHD2 timed out');
    }
    slews.add(guiderSilentOk);
    log.add('slew');
    return guider;
  }

  @override
  Future<GuiderForMove> mountPark(
    String deviceId, {
    bool forSafety = false,
  }) async {
    parks++;
    return guider;
  }

  @override
  Future<GuiderForMove> mountFindHome(String deviceId) async {
    homes++;
    return guider;
  }
}

class _TestBackendNotifier extends BackendNotifier {
  _TestBackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}
