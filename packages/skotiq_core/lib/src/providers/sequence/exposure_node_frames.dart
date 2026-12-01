import '../../models/sequence/sequence_models.dart' show NodeStatus;
import 'node_exposure_tally.dart';
import 'package:skotiq_bridge/events.dart'
    show InstructionProgressDetail, InstructionProgressDetail_Exposure;

/// An exposure step's frames, as every surface that counts them reads them.
class ExposureNodeFrames {
  const ExposureNodeFrames({
    required this.captured,
    required this.planned,
    this.inFlight = 0,
  });

  /// Frames the step has captured in its current pass.
  final int captured;

  /// Frames the step plans for the pass, or null when nothing says.
  final int? planned;

  /// The 1-based frame exposing now, or 0 when none is.
  final int inFlight;

  @override
  bool operator ==(Object other) =>
      other is ExposureNodeFrames &&
      other.captured == captured &&
      other.planned == planned &&
      other.inFlight == inFlight;

  @override
  int get hashCode => Object.hash(captured, planned, inFlight);

  @override
  String toString() =>
      'ExposureNodeFrames($captured/$planned, inFlight $inFlight)';
}

/// The rules on which the surfaces that count frames still differ.
class ExposureFramesRules {
  const ExposureFramesRules({
    this.successMeansAll = false,
    this.statusWhenSilent = false,
  });

  /// A step whose status is success has captured every planned frame.
  final bool successMeansAll;

  /// With no report at all, the status answers against the step's own count:
  /// success is every planned frame, a started step none; a pending step has
  /// no frames to show.
  final bool statusWhenSilent;
}

/// The frames an exposure step has captured, planned and is exposing, from
/// what the run reported for it, in one order: the per-step [tally], then
/// the typed Exposure report [typed], then its [status]. The typed report's
/// `frame` is the number of frames captured: the native executor sends it
/// after each frame is saved. [plannedFallback] is the step's own count.
/// Null when nothing reports any frames.
ExposureNodeFrames? exposureNodeFrames({
  NodeExposureTally? tally,
  InstructionProgressDetail? typed,
  NodeStatus? status,
  int? plannedFallback,
  ExposureFramesRules rules = const ExposureFramesRules(),
}) {
  final running = status == NodeStatus.running;
  int exposingAfter(int captured, int planned) =>
      running && captured < planned ? captured + 1 : 0;

  if (tally != null) {
    final planned = tally.planned > 0 ? tally.planned : plannedFallback;
    if (planned == null) {
      return ExposureNodeFrames(
        captured: tally.captured,
        planned: null,
        inFlight: running ? tally.captured + 1 : 0,
      );
    }
    final captured = tally.captured.clamp(0, planned);
    return ExposureNodeFrames(
      captured: captured,
      planned: planned,
      inFlight: exposingAfter(captured, planned),
    );
  }

  if (typed is InstructionProgressDetail_Exposure && typed.total > 0) {
    final total = typed.total;
    if (rules.successMeansAll && status == NodeStatus.success) {
      return ExposureNodeFrames(captured: total, planned: total);
    }
    final captured = typed.frame.clamp(0, total);
    return ExposureNodeFrames(
      captured: captured,
      planned: total,
      inFlight: exposingAfter(captured, total),
    );
  }

  final planned = plannedFallback;
  if (!rules.statusWhenSilent || planned == null) return null;
  return switch (status) {
    NodeStatus.success => ExposureNodeFrames(
      captured: planned,
      planned: planned,
    ),
    NodeStatus.running ||
    NodeStatus.failure ||
    NodeStatus.skipped ||
    NodeStatus.cancelled => ExposureNodeFrames(captured: 0, planned: planned),
    NodeStatus.pending || null => null,
  };
}
