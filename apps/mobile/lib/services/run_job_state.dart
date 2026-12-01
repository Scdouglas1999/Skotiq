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
/// it does; otherwise its name does.
RunningStepKind runningStepKind(SequenceProgress progress) {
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
  if (progress.currentNodeName case final name?) {
    final node = name.toLowerCase();
    if (node.contains('autofocus') || node.contains('focus')) {
      return RunningStepKind.focusing;
    }
    if (node.contains('center')) return RunningStepKind.centering;
    if (node.contains('guid')) return RunningStepKind.guiding;
  }
  return RunningStepKind.other;
}
