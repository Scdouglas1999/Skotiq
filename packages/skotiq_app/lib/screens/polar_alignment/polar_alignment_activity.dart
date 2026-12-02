import 'package:skotiq_core/bridge_events.dart'
    show
        InstructionProgressDetail_PolarAlignment,
        PolarAlignActivity,
        PolarAlignStep;
import 'package:skotiq_core/models.dart';

import 'polar_alignment_error_format.dart';
import '../../widgets/activity_line.dart' show formatActivityDuration;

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

/// One status of a polar alignment run, from the polar alignment screen's
/// state or a sequence step's report.
typedef PolarRunReading = ({
  PolarAlignActivity? activity,
  PolarAlignStep? step,
  int point,
  bool adjusting,
  int? iteration,
  String? solver,
  DateTime? since,
  double? durationSecs,
  DateTime? lastSolvedAt,
  String statusMessage,
});

/// The activity line of a live run at [now].
PolarRunActivityView polarRunActivityView(
  PolarAlignmentState state,
  DateTime now,
) =>
    polarReadingActivityView(
      (
        activity: state.activity,
        step: state.step,
        point: state.currentPoint,
        adjusting: state.phase == PolarAlignPhase.adjusting,
        iteration: state.iteration,
        solver: state.solver,
        since: state.activitySince,
        durationSecs: state.activityDurationSecs,
        lastSolvedAt: state.lastSolvedAt,
        statusMessage: state.statusMessage,
      ),
      now,
    );

/// The activity line of a sequence's polar alignment step at [now], from its
/// report and the report's status line [text].
PolarRunActivityView polarStepActivityView(
  InstructionProgressDetail_PolarAlignment report,
  String text,
  DateTime now,
) {
  final adjusting = report.iteration > 0;
  final step = switch (report.activity) {
    _ when adjusting => null,
    PolarAlignActivity.slewing =>
      report.point == 0 ? PolarAlignStep.slewToPole : PolarAlignStep.rotate,
    PolarAlignActivity.rotatingByHand => PolarAlignStep.rotateByHand,
    PolarAlignActivity.exposing ||
    PolarAlignActivity.downloading =>
      PolarAlignStep.capture,
    PolarAlignActivity.solving => PolarAlignStep.solve,
    _ => null,
  };
  final view = polarReadingActivityView(
    (
      activity: report.activity,
      step: step,
      point: report.point,
      adjusting: adjusting,
      iteration: adjusting ? report.iteration : null,
      solver: null,
      since: DateTime.fromMillisecondsSinceEpoch(
        report.sinceUnixMs.toInt(),
        isUtc: true,
      ),
      durationSecs: report.durationSecs,
      lastSolvedAt: null,
      statusMessage: text,
    ),
    now,
  );
  // A step's report does not carry when the last frame solved, and its
  // label already names the frame.
  return (
    label: view.label,
    timer: view.timer,
    detail: null,
    failed: view.failed,
  );
}

/// The activity line of [reading] at [now].
PolarRunActivityView polarReadingActivityView(
  PolarRunReading reading,
  DateTime now,
) {
  final adjusting = reading.adjusting;
  final at = polarRunEffectivePoint(reading.step, reading.point);
  final iteration = adjusting ? reading.iteration : null;
  final frame = iteration != null
      ? 'frame $iteration'
      : adjusting
          ? 'the frame'
          : 'point $at of 3';
  final solver = reading.solver;
  final since = reading.since;
  final elapsed = since == null ? null : _nonNegative(now.difference(since));
  final duration = reading.durationSecs;
  final total = duration == null
      ? null
      : Duration(milliseconds: (duration * 1000).round());

  String? left() => elapsed == null || total == null
      ? null
      : '${formatActivityDuration(_nonNegative(total - elapsed))} left';
  String? counting() =>
      elapsed == null ? null : formatActivityDuration(elapsed);

  final (String label, String? timer) = switch (reading.activity) {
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
        reading.step == PolarAlignStep.slewToPole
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
    PolarAlignActivity.retrying => (reading.statusMessage, null),
    // Starting and stopping carry no step; the stop is timed from the click.
    null when reading.step == null && reading.statusMessage.isNotEmpty => (
        reading.statusMessage,
        counting(),
      ),
    null when adjusting => (
        reading.statusMessage.isEmpty ? 'Adjusting' : reading.statusMessage,
        null,
      ),
    null => (polarRunActivityLabel(reading.step, reading.point), null),
  };

  String? detail;
  if (iteration != null) {
    final lastSolved = reading.lastSolvedAt;
    detail = lastSolved == null
        ? 'Frame $iteration · no frame solved yet'
        : 'Frame $iteration · last solve '
            '${formatActivityDuration(_nonNegative(now.difference(lastSolved)))} ago';
  }

  return (
    label: label,
    timer: timer,
    detail: detail,
    failed: reading.activity == PolarAlignActivity.retrying,
  );
}

Duration _nonNegative(Duration d) => d.isNegative ? Duration.zero : d;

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
