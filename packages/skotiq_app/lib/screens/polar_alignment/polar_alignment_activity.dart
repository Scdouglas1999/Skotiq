import 'package:skotiq_core/bridge_events.dart' show PolarAlignStep;
import 'package:skotiq_core/models.dart';

import 'polar_alignment_error_format.dart';

/// Which measurement point the published status is talking about.
///
/// `point` is the point the run has measured; a rotation, by the mount or by
/// hand, is on its way to the next one, and the screen names that
/// destination.
int polarRunEffectivePoint(PolarAlignStep? step, int point) => switch (step) {
      PolarAlignStep.rotate || PolarAlignStep.rotateByHand => point + 1,
      _ => point,
    };

/// The activity line of a measuring run, from the step its last status names.
String polarRunActivityLabel(PolarAlignStep? step, int point) {
  final at = polarRunEffectivePoint(step, point);
  return switch (step) {
    PolarAlignStep.slewToPole => 'Slewing to the pole region',
    PolarAlignStep.solve => 'Plate solving point $at of 3',
    PolarAlignStep.rotate => 'Slewing to point $at of 3',
    PolarAlignStep.rotateByHand => 'Rotating to point $at of 3',
    PolarAlignStep.capture => 'Capturing point $at of 3',
    _ => 'Point $at of 3',
  };
}

/// Whether the run's last status is a measuring point's plate solve.
bool polarRunIsSolving(PolarAlignmentState state) =>
    state.step == PolarAlignStep.solve;

/// Whether a polar alignment run is in progress: measuring or adjusting.
bool polarRunIsLive(PolarAlignmentState state) =>
    state.phase == PolarAlignPhase.measuring ||
    state.phase == PolarAlignPhase.adjusting;

/// One line saying what a live run is doing, for surfaces outside the polar
/// alignment screen: "Capturing point 2 of 3", or "Adjusting · 36' 50"" once
/// the adjustment phase has a measurement. Null when no run is live.
String? polarRunSummary(PolarAlignmentState state) {
  switch (state.phase) {
    case PolarAlignPhase.measuring:
      return polarRunActivityLabel(state.step, state.currentPoint);
    case PolarAlignPhase.adjusting:
      final error = state.currentError;
      return error == null
          ? 'Adjusting · waiting for a frame'
          : 'Adjusting · ${formatPolarError(error.totalError)} off';
    case PolarAlignPhase.idle:
    case PolarAlignPhase.complete:
    case PolarAlignPhase.error:
      return null;
  }
}
