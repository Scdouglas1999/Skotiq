import '../../models/darkroom/darkroom_job.dart';

/// A `darkroom_jobs` row a dead process left `running`, as read at start-up
/// before the recovery rewrites it.
///
/// It tells which stage of the post-session pass the kill landed in: the
/// integrate enqueues the Darkroom job only after the masters exist, so a row
/// here means the integration for that session had finished and the draft is
/// what stopped.
class InterruptedDarkroomJob {
  const InterruptedDarkroomJob({
    required this.jobId,
    required this.sessionId,
    required this.kind,
    required this.createdAt,
    required this.progress,
    required this.attempts,
  });

  factory InterruptedDarkroomJob.of(DarkroomJob job) => InterruptedDarkroomJob(
    jobId: job.id!,
    sessionId: job.sessionId,
    kind: job.kind,
    createdAt: job.createdAt,
    progress: job.progress,
    attempts: job.attempts,
  );

  final int jobId;

  /// The session the job was processing, or null for a job queued outside
  /// one, which no session-scoped marker can match.
  final int? sessionId;

  final DarkroomJobKind kind;
  final DateTime createdAt;

  /// Fraction complete as the dead attempt last reported it.
  final double progress;

  /// How many times the job had been started, including the attempt that died.
  final int attempts;

  /// Whether the recovery re-queues this job rather than failing it.
  bool get willRetry => attempts < kDarkroomJobMaxAttempts;

  /// Whether this row is the Darkroom pass the marker written at
  /// [markerStartedAtUtc] for [markerSessionId] was covering.
  ///
  /// Identity, not "same session": a night also carries the operator's
  /// "Process now" runs, and reading one of those as this pass would claim the
  /// integrate had finished on a night whose masters may be half-written. The
  /// marker's pass is always `dawn` (`runDawnForSession`) and cannot predate
  /// the marker; the instant is floored to the whole second `created_at` is
  /// stored in.
  bool isPassFor(int markerSessionId, DateTime markerStartedAtUtc) {
    if (sessionId != markerSessionId) return false;
    if (kind != DarkroomJobKind.dawn) return false;
    return createdAt.millisecondsSinceEpoch ~/ 1000 >=
        markerStartedAtUtc.millisecondsSinceEpoch ~/ 1000;
  }
}
