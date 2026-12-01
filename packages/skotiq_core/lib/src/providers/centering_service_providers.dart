import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'notification_router_provider.dart' show notificationRouterProvider;
import '../services/centering_service.dart';
import 'constellation_provider.dart' show coImagingSessionServiceProvider;
import 'equipment_provider.dart';
import 'host_role.dart';
import 'logging_service_provider.dart';

/// Where this app's centering runs.
final centeringRunnerProvider = Provider<CenteringRunner>((ref) {
  final host = ref.watch(remoteHostProvider);
  return host == null
      ? const NativeCenteringRunner()
      : HostCenteringRunner(host.pointing);
});

/// The readers a [CenteringService] built in [ref]'s container takes.
CenteringReaders centeringReadersOf(Ref ref) => CenteringReaders(
  mount: () => ref.read(mountStateProvider),
  camera: () => ref.read(cameraStateProvider),
  filterWheel: () => ref.read(filterWheelStateProvider),
  coImaging: () => ref.read(coImagingSessionServiceProvider),
  logger: () => ref.read(loggingServiceProvider),
);

final centeringServiceProvider = Provider<CenteringService>((ref) {
  final service = CenteringService(
    centeringReadersOf(ref),
    runner: ref.watch(centeringRunnerProvider),
    notices: () => ref.read(notificationRouterProvider),
  );
  ref.onDispose(service.retire);
  return service;
});

final centeringStatusProvider = StateProvider<CenteringStatus>((ref) {
  return CenteringStatus.idle();
});

final lastCenteringResultProvider = StateProvider<CenteringResult?>(
  (ref) => null,
);
