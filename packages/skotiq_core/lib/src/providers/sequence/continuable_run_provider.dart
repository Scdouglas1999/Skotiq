import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../backend/roles/sequencer_backend.dart';
import '../../models/sequence/continuable_run.dart';
import '../backend_provider.dart' show sequencerBackendProvider;
import 'sequence_progress.dart' show sequenceExecutionStateProvider;

/// Reads the imaging host's checkpoint: the run it lets the operator
/// continue, or null. Throws when the checkpoint cannot be read.
Future<ContinuableRun?> readContinuableRun(SequencerBackend backend) async =>
    ContinuableRun.of(await backend.getCheckpointInfo());

/// The run the imaging host's checkpoint lets the operator continue, read
/// again whenever a run starts, pauses or ends. An error when the checkpoint
/// cannot be read.
final continuableRunProvider = FutureProvider.autoDispose<ContinuableRun?>((
  ref,
) {
  ref.watch(sequenceExecutionStateProvider);
  return readContinuableRun(ref.watch(sequencerBackendProvider));
});
