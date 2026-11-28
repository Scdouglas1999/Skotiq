import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'backend_provider.dart';
import 'frame_record_updates.dart';
import '../services/plate_solve_service.dart';

final plateSolveServiceProvider = Provider<PlateSolveService>((ref) {
  ref.watch(backendProvider);
  final service = PlateSolveService(
    ref,
    // A no-op on a linked client, whose database is not the host's.
    keepWithFrame: (path, result) =>
        ref.read(backgroundSolveRecorderProvider)(path, result),
  );
  ref.onDispose(service.retire);
  return service;
});
