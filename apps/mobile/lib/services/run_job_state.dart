import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/bridge_events.dart'
    show
        InstructionProgressDetail_Center,
        InstructionProgressDetail_Exposure,
        InstructionProgressDetail_ExposureAdjusted,
        InstructionProgressDetail_SmartExposure;

/// What the running step does, as far as the phone can tell.
enum RunningStepKind { exposing, centering, focusing, guiding, other }

/// Reads the running step: its last centering or exposure reading says what
/// it does; otherwise its type in [plan] does. Only a step the phone's plan
/// does not hold is read by its name.
RunningStepKind runningStepKind(SequenceProgress progress, {Sequence? plan}) {
  final reading = progress.nodeProgressStructuredDetail[progress.currentNodeId];
  switch (reading) {
    case InstructionProgressDetail_Center():
      return RunningStepKind.centering;
    case InstructionProgressDetail_Exposure() ||
        InstructionProgressDetail_SmartExposure() ||
        InstructionProgressDetail_ExposureAdjusted():
      return RunningStepKind.exposing;
    default:
      break;
  }
  // An autofocus reading does not decide: an exposure step keeps the reading
  // of a refocus it ran until its next frame is recorded, and an autofocus
  // reports one only once it has measured a point.
  final node = plan?.nodes[progress.currentNodeId];
  if (node != null) {
    return switch (node.kind.activity) {
      NodeActivity.capture => RunningStepKind.exposing,
      NodeActivity.center => RunningStepKind.centering,
      NodeActivity.focus => RunningStepKind.focusing,
      NodeActivity.guide => RunningStepKind.guiding,
      NodeActivity.slew || NodeActivity.flip || null => RunningStepKind.other,
    };
  }
  if (progress.currentNodeName case final name?) {
    final named = name.toLowerCase();
    if (named.contains('focus')) return RunningStepKind.focusing;
    if (named.contains('center')) return RunningStepKind.centering;
    if (named.contains('guid')) return RunningStepKind.guiding;
  }
  return RunningStepKind.other;
}
