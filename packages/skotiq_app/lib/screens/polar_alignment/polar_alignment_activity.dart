import 'package:skotiq_core/bridge_events.dart'
    show PolarAlignActivity, PolarAlignStep;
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

/// What a live run's activity line says at [now]: what the rig is doing,
/// its timer, the adjustment frame and the age of its last solve, and
/// whether it reports a failed frame.
typedef PolarRunActivityView = ({
  String label,
  String? timer,
  String? detail,
  bool failed,
});

/// The activity line of a live run at [now].
PolarRunActivityView polarRunActivityView(
  PolarAlignmentState state,
  DateTime now,
) {
  final adjusting = state.phase == PolarAlignPhase.adjusting;
  final at = polarRunEffectivePoint(state.step, state.currentPoint);
  final iteration = adjusting ? state.iteration : null;
  final frame = iteration != null
      ? 'frame $iteration'
      : adjusting
          ? 'the frame'
          : 'point $at of 3';
  final solver = state.solver;
  final since = state.activitySince;
  final elapsed = since == null ? null : _nonNegative(now.difference(since));
  final duration = state.activityDurationSecs;
  final total = duration == null
      ? null
      : Duration(milliseconds: (duration * 1000).round());

  String? left() => elapsed == null || total == null
      ? null
      : '${formatActivityDuration(_nonNegative(total - elapsed))} left';
  String? counting() =>
      elapsed == null ? null : formatActivityDuration(elapsed);

  final (String label, String? timer) = switch (state.activity) {
    PolarAlignActivity.exposing => (
        'Exposing $frame',
        elapsed == null || total == null
            ? null
            : '${formatActivityDuration(elapsed > total ? total : elapsed)} '
                'of ${formatActivityDuration(total)}',
      ),
    PolarAlignActivity.downloading => ('Downloading $frame', counting()),
    PolarAlignActivity.solving => (
        solver == null ? 'Solving $frame' : 'Solving $frame with $solver',
        counting(),
      ),
    PolarAlignActivity.slewing => (
        state.step == PolarAlignStep.slewToPole
            ? 'Slewing to the pole region'
            : 'Slewing to point $at of 3',
        counting(),
      ),
    PolarAlignActivity.rotatingByHand => (
        'Turn the mount to point $at of 3',
        left(),
      ),
    PolarAlignActivity.calculating => ('Calculating the polar axis', null),
    // The status names the pause before the next frame.
    PolarAlignActivity.retrying => (state.statusMessage, null),
    // Starting and stopping carry no step; the stop is timed from the click.
    null when state.step == null && state.statusMessage.isNotEmpty => (
        state.statusMessage,
        counting(),
      ),
    null when adjusting => (
        state.statusMessage.isEmpty ? 'Adjusting' : state.statusMessage,
        null,
      ),
    null => (polarRunActivityLabel(state.step, state.currentPoint), null),
  };

  String? detail;
  if (iteration != null) {
    final lastSolved = state.lastSolvedAt;
    detail = lastSolved == null
        ? 'Frame $iteration · no frame solved yet'
        : 'Frame $iteration · last solve '
            '${formatActivityDuration(_nonNegative(now.difference(lastSolved)))} ago';
  }

  return (
    label: label,
    timer: timer,
    detail: detail,
    failed: state.activity == PolarAlignActivity.retrying,
  );
}

Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;

/// "7 s", "1 min 05 s".
String formatActivityDuration(Duration d) {
  final seconds = d.inSeconds;
  if (seconds < 60) return '$seconds s';
  final rest = (seconds % 60).toString().padLeft(2, '0');
  return '${seconds ~/ 60} min $rest s';
}

/// Whether a polar alignment run is in progress: measuring or adjusting.
bool polarRunIsLive(PolarAlignmentState state) =>
    state.phase == PolarAlignPhase.measuring ||
    state.phase == PolarAlignPhase.adjusting;

/// One line saying what a live run is doing, for surfaces outside the polar
/// alignment screen: the activity line ("Exposing point 2 of 3"), or
/// "Adjusting · 36' 50" off" once the adjustment phase has a measurement and
/// its frames are not failing. Null when no run is live.
String? polarRunSummary(PolarAlignmentState state) {
  switch (state.phase) {
    case PolarAlignPhase.measuring:
      return polarRunActivityView(state, DateTime.now()).label;
    case PolarAlignPhase.adjusting:
      final view = polarRunActivityView(state, DateTime.now());
      final error = state.currentError;
      if (view.failed || error == null) return view.label;
      return 'Adjusting · ${formatPolarError(error.totalError)} off';
    case PolarAlignPhase.idle:
    case PolarAlignPhase.complete:
    case PolarAlignPhase.error:
      return null;
  }
}
