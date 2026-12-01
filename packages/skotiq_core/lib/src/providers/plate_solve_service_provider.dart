import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'async_scope.dart';
import 'backend_provider.dart';
import 'logging_service_provider.dart';
import 'settings_provider.dart';
import 'frame_record_updates.dart';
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
  );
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
