import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/models/backend/backend_types.dart';
import 'package:skotiq_core/src/models/notification/notification_categories.dart';
import 'package:skotiq_core/src/providers/device_control_ports.dart';
import 'package:skotiq_core/src/services/device_reconnect_coordinator.dart';
import 'package:skotiq_core/src/services/notification/notification_router.dart';

import '../mocks/mock_backend.dart';

class _MockRouter extends Mock implements NotificationRouter {}

/// A lost or returned device is passed to the run, which decides what it does
/// to the run (native `executor::device_loss`); the coordinator tells the
/// operator when the run's checkpoint was not saved.
void main() {
  late MockBackend backend;
  late _MockRouter router;
  late ProviderContainer container;

  setUpAll(() {
    registerMocktailFallbackValues();
    registerFallbackValue(NotificationCategory.checkpointFailed);
    registerFallbackValue(EventSeverity.info);
  });

  setUp(() {
    backend = MockBackend();
    router = _MockRouter();
    when(
      () => router.routeRendered(
        category: any(named: 'category'),
        title: any(named: 'title'),
        body: any(named: 'body'),
        severity: any(named: 'severity'),
      ),
    ).thenReturn(const NotificationRouteOutcome.dispatched([]));
    when(
      () => backend.sequencerDeviceLost(any()),
    ).thenAnswer((_) async => (checkpointError: null, pauseError: null));
    when(
      () => backend.sequencerDeviceBack(any()),
    ).thenAnswer((_) async => true);
    container = ProviderContainer();
  });

  tearDown(() => container.dispose());

  DeviceReconnectCoordinator coordinator({bool hostOwnsRecovery = false}) =>
      container.read(
        Provider(
          (ref) => DeviceReconnectCoordinator(
            log: deviceControlPortsOf(ref).log,
            backend: backend,
            hostOwnsRecovery: hostOwnsRecovery,
            surfaceReconnecting: (_) {},
            notices: () => router,
          ),
        ),
      );

  test('a lost device is passed to the run by its wire name', () async {
    await coordinator().onDeviceDisconnected('camera', 'sim_camera_1');
    await coordinator().onDeviceDisconnected('focuser', 'sim_focuser_1');

    verify(() => backend.sequencerDeviceLost('camera')).called(1);
    verify(() => backend.sequencerDeviceLost('focuser')).called(1);
    verifyNever(
      () => router.routeRendered(
        category: any(named: 'category'),
        title: any(named: 'title'),
        body: any(named: 'body'),
        severity: any(named: 'severity'),
      ),
    );
  });

  test('a checkpoint the run could not save is told once', () async {
    when(
      () => backend.sequencerDeviceLost(any()),
    ).thenAnswer((_) async => (checkpointError: 'disk full', pauseError: null));

    await coordinator().onDeviceDisconnected('mount', 'sim_mount_1');

    verify(
      () => router.routeRendered(
        category: NotificationCategory.checkpointFailed,
        title: 'Checkpoint Failed',
        body: 'Failed to save a sequence checkpoint after mount disconnected.',
        severity: EventSeverity.error,
      ),
    ).called(1);
  });

  test('a returned device is passed to the run by its wire name', () async {
    await coordinator().onAuthoritativeDeviceConnected(
      DeviceType.filterWheel,
      'sim_wheel_1',
    );
    await coordinator().onAuthoritativeDeviceConnected(
      DeviceType.camera,
      'sim_camera_1',
    );

    verify(() => backend.sequencerDeviceBack('filterwheel')).called(1);
    verify(() => backend.sequencerDeviceBack('camera')).called(1);
  });

  test('a run whose resume fails is left as it is', () async {
    when(
      () => backend.sequencerDeviceBack(any()),
    ).thenThrow(Exception('the mount is not where it says'));

    await coordinator().onAuthoritativeDeviceConnected(
      DeviceType.mount,
      'sim_mount_1',
    );
  });

  test('a linked client passes nothing to its own run', () async {
    final linked = coordinator(hostOwnsRecovery: true);
    await linked.onDeviceDisconnected('camera', 'sim_camera_1');
    await linked.onAuthoritativeDeviceConnected(
      DeviceType.camera,
      'sim_camera_1',
    );

    verifyNever(() => backend.sequencerDeviceLost(any()));
    verifyNever(() => backend.sequencerDeviceBack(any()));
  });
}
