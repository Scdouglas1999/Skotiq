/// How many frames each exposure node has actually captured — the ONE channel
/// that only exposure-shaped progress can write.
///
/// Counting frames by parsing the node's *display string* out of
/// `SequenceProgress.nodeProgressDetail[nodeId]` cannot work. That map is a
/// single slot shared by every instruction that reports against the node, and
/// the native executor writes it several times per node from different
/// producers. A log one millisecond after a four-frame burst finishes shows how
/// the count dies:
///
/// ```
/// 04:10:05.978257  NodeProgress node=7837c026… instruction=Exposure          progress=100%
/// 04:10:05.978300  NodeProgress node=7837c026… instruction=IntegrationBudget progress=0%
/// 04:10:05.978320  NodeProgress node=9617e5f0… instruction=AdaptiveExposure  progress=0%
/// ```
///
/// `emit_budget_progress` (native `node/instructions/expose.rs`) fires once per
/// successful burst, against the SAME node id, and overwrites both the string
/// detail and the structured detail with an `IntegrationBudget` payload that no
/// exposure parser can read, so the card falls back to frame 0 and prints
/// "0 / 4 frames" with four empty boxes — directly above the four thumbnails
/// the node just captured. The next node opens with an `AdaptiveExposure`
/// payload at 0%, which reads back as exactly the same "0 / 4 frames", so the
/// card cannot tell "captured everything" from "captured nothing".
///
/// No fix on the reader side — node status, a retention window, a second string
/// wording — can recover it: the number is gone from the provider before any
/// reader runs. This tally is a separate slot, so an unrelated instruction
/// reporting against the node cannot erase the frames it took.
library;

import '../../backend/bridge_events.dart';
import 'run_record.dart';

/// Frames captured, and frames planned, for one exposure node's current pass.
class NodeExposureTally {
  /// Frames the executor has reported CAPTURED for this node.
  final int captured;

  /// Frames the node planned for this pass; 0 when its report gives no total
  /// (a Smart Exposure, whose count is the step's own).
  final int planned;

  /// A Smart Exposure's frames by filter, as its step reports them; null for
  /// a step counted by its exposure bursts.
  final Map<String, int>? byFilter;

  const NodeExposureTally({
    required this.captured,
    required this.planned,
    this.byFilter,
  });

  @override
  bool operator ==(Object other) =>
      other is NodeExposureTally &&
      other.captured == captured &&
      other.planned == planned &&
      _sameCounts(other.byFilter, byFilter);

  @override
  int get hashCode => Object.hash(captured, planned);

  @override
  String toString() => 'NodeExposureTally($captured/$planned)';
}

/// Per-node captured-frame tally, keyed by node id.
final nodeExposureTallyProvider = runRecordProvider.select((run) => run.tally);

/// Fold one sequencer event into the per-node exposure tally.
///
/// Only a node-addressed `Exposure` structured progress is counted.
/// `ExposureStarted` / `ExposureCompleted` name no node, and attributing them
/// to the current node credits the next node with the previous node's last
/// frame when `NodeStarted` overtakes it.
void applyRunEventToNodeExposureTally(
  RunRecordNotifier tally,
  SequencerEvent event,
) {
  switch (event) {
    case SequencerEvent_NodeStarted(:final nodeId):
      tally.startNode(nodeId);
    case SequencerEvent_InstructionProgress(:final nodeId)
        when nodeId.isNotEmpty:
      // The native per-frame callback fires after a frame lands, so `frame` is
      // the number of frames CAPTURED, not the one in flight.
      switch (event.report) {
        case InstructionProgressDetail_Exposure(:final frame, :final total):
          tally.recordFrames(nodeId, captured: frame, planned: total);
        // A Smart Exposure's bursts report under its node id, each counting
        // from 1; the step's own report after each burst holds its count.
        case InstructionProgressDetail_SmartExposure(
          :final currentFilter,
          :final frameInPlan,
        ):
          tally.recordFilterFrames(
            nodeId,
            filter: currentFilter,
            frames: frameInPlan,
          );
        default:
      }
    default:
      return;
  }
}

bool _sameCounts(Map<String, int>? a, Map<String, int>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (final MapEntry(:key, :value) in a.entries) {
    if (b[key] != value) return false;
  }
  return true;
}
