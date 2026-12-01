import '../backend/sequencer_status.dart';

/// How long a run stays on offer after it ended.
const Duration kContinueSessionMaxAge = Duration(days: 7);

/// The run the imaging host's checkpoint lets the operator continue.
///
/// A run that was stopped, failed or ended early keeps its checkpoint as well
/// as one the app died under; all of them can be continued. Restoring loads
/// the plan and its progress, and nothing moves until the operator presses
/// Start.
class ContinuableRun {
  const ContinuableRun(this.checkpoint);

  final CheckpointInfo checkpoint;

  /// The run [info] describes, or null when it cannot be continued.
  static ContinuableRun? of(CheckpointInfo? info) =>
      info != null && info.canResume ? ContinuableRun(info) : null;

  /// The run's `sequence_runs.id`; null for a checkpoint written before the
  /// checkpoint recorded it.
  int? get runId => checkpoint.sequenceRunId;

  /// The run's `imaging_sessions.id`; null for a checkpoint written before
  /// the checkpoint recorded it.
  int? get sessionId => checkpoint.imagingSessionId;

  CheckpointRunKind get kind => checkpoint.kind;

  /// How old the checkpoint is now, from its save time. A host that reports
  /// a cached age keeps reporting the age it had when first read.
  int ageSeconds({DateTime? now}) {
    final age = (now ?? DateTime.now())
        .toUtc()
        .difference(checkpoint.timestamp.toUtc())
        .inSeconds;
    return age < 0 ? 0 : age;
  }

  /// Whether launch raises this run as an interrupted one: only a run the app
  /// died under, with something to restore, saved within the Continue
  /// Session window. A stopped, failed or ended-early run is continued from
  /// History instead of being raised at every launch.
  bool offersRecoveryAtLaunch({DateTime? now}) =>
      checkpoint.wasInterrupted &&
      (checkpoint.completedExposures > 0 ||
          checkpoint.completedIntegrationSecs > 0) &&
      ageSeconds(now: now) <= kContinueSessionMaxAge.inSeconds;
}
