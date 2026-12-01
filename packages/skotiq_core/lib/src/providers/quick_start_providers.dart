import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/skotiq_backend.dart';
import '../models/sequence/continuable_run.dart';
import '../services/quick_start_service.dart';
import '../utils/logging_service.dart';
import 'backend_provider.dart';
import 'database_provider.dart';
import 'host_role.dart';
import 'sequence/continuable_run_provider.dart' show readContinuableRun;
import 'session_provider.dart' show sequenceCheckpointsDaoProvider;

Future<ContinuableRun?> _safeContinuableRun(SkotiqBackend backend) async {
  try {
    return await readContinuableRun(backend);
  } catch (error, stackTrace) {
    Log.warning(
      'QuickStartService: checkpoint availability check failed: $error',
      source: 'QuickStartService',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  }
}

/// The Continue Session rows of whichever machine is the imaging host.
final quickStartRecordsProvider = hostRoleProvider<QuickStartRecords>(
  here: (ref) => LocalQuickStartRecords(
    sessionsDao: ref.watch(sessionsDaoProvider),
    profilesDao: ref.watch(equipmentProfilesDaoProvider),
    targetsDao: ref.watch(targetsDaoProvider),
    sequencesDao: ref.watch(sequencesDaoProvider),
    checkpointsDao: ref.watch(sequenceCheckpointsDaoProvider),
  ),
  linked: (ref, host) => HostQuickStartRecords(
    sessions: host.records,
    targets: host.records,
    sequences: host.records,
    profiles: host.records,
  ),
);

/// The run the Continue Session prompt offers, with the backend's checkpoint.
final quickStartContextProvider = FutureProvider<QuickStartContext?>((
  ref,
) async {
  final backend = ref.watch(backendProvider);
  final context = await loadQuickStartContext(
    ref.watch(quickStartRecordsProvider),
    now: DateTime.now(),
  );
  if (context == null) return null;
  return context.withContinuableRun(await _safeContinuableRun(backend));
});
