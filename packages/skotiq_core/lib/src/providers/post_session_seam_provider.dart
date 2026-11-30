import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import '../models/imaging/integration_settings.dart';
import 'backend_provider.dart';
import 'linked_host.dart';
import '../services/post_session_seam.dart';

/// Provider for the production [PostSessionSeam]. Tests override this with a
/// fake so the orchestration services run end-to-end without native code.
///
/// The active backend is passed so [PostSessionSeam.integrationProgress] can
/// filter its event stream for the native `IntegrationProgress` events.
final postSessionSeamProvider = Provider<PostSessionSeam>((ref) {
  return BridgePostSessionSeam(
    backend: ref.watch(backendProvider),
    host: ref.watch(linkedHostPostSessionProvider),
  );
});

/// This machine's native post-session pipeline, which the host's
/// `/api/post-session/*` routes run.
final postSessionPipelineProvider = Provider<PostSessionPipeline>(
  (ref) => const PostSessionPipeline(),
);

/// The rejector the engine runs for [subCount] subs when the settings name
/// [reject].
typedef RejectionResolver =
    RejectAlgorithm Function(RejectAlgorithm reject, int subCount);

/// The engine's own rejection rule, so a readout names what will run.
final rejectionResolverProvider = Provider<RejectionResolver>(
  (ref) =>
      (reject, subCount) => RejectAlgorithm.fromWire(
        bridge.apiResolvedRejection(reject: reject.wire, subCount: subCount),
      ),
);
