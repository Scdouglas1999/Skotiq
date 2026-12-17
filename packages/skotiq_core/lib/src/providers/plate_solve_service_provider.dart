import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'async_scope.dart';
import 'backend_provider.dart';
import 'logging_service_provider.dart';
import 'settings_provider.dart';
import 'frame_record_updates.dart';
import 'equipment/mount_state_provider.dart';
import 'session_provider.dart';
import '../models/equipment/equipment_models.dart' show DeviceConnectionState;
import '../services/plate_solve_service.dart';

final plateSolveStateProvider = StateProvider<PlateSolveState>((ref) {
  return const PlateSolveState();
});

/// The readers a [PlateSolveService] built in [ref]'s container takes.
PlateSolveReaders plateSolveReadersOf(Ref ref) {
  final controller = ref.read(plateSolveStateProvider.notifier);
  return PlateSolveReaders(
    state: () => ref.read(plateSolveStateProvider),
    setState: (state) =>
        ref.read(plateSolveStateProvider.notifier).state = state,
    clearState: () => controller.state = const PlateSolveState(),
    logger: () => ref.read(loggingServiceProvider),
    appSettings: () => ref.read(appSettingsProvider).valueOrNull,
    knownPosition: () => bestKnownPosition(ref),
  );
}

/// Where the field most likely is, as (RA hours, Dec degrees): the connected
/// mount's report, else the session target, else the last successful solve.
(double, double)? bestKnownPosition(Ref ref) {
  final mount = ref.read(mountStateProvider);
  if (mount.connectionState == DeviceConnectionState.connected) {
    final (ra, dec) = (mount.ra, mount.dec);
    if (ra != null && dec != null) return (ra, dec);
  }
  final session = ref.read(sessionStateProvider);
  final (ra, dec) = (session.targetRa, session.targetDec);
  if (ra != null && dec != null) return (ra, dec);
  final last = ref.read(plateSolveStateProvider).lastResult;
  if (last != null && last.success && last.ra.isFinite && last.dec.isFinite) {
    return (last.ra / 15.0, last.dec);
  }
  return null;
}

final plateSolveServiceProvider = Provider<PlateSolveService>((ref) {
  ref.watch(backendProvider);
  final service = PlateSolveService(
    plateSolveReadersOf(ref),
    host: ref.providerBackendScope(),
    // A no-op on a linked client, whose database is not the host's.
    keepWithFrame: (path, result) =>
        ref.read(backgroundSolveRecorderProvider)(path, result),
  );
  ref.onDispose(service.retire);
  return service;
});
