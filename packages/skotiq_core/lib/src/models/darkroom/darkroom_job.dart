/// The durable Darkroom job record: one unit of overnight Darkroom work whose
/// state survives a crash, a force quit, or safing mid-run.
///
/// A [DarkroomJob] maps 1:1 to a row of the `darkroom_jobs` table (see
/// `database/schema/darkroom.drift`) and is read/written through
/// [DarkroomJobsDao].
///
/// The in-memory `JobManager` under `apps/desktop/lib/headless_api/` is purged
/// at 24 h and cleared on server stop, and does not exist at all in the GUI
/// path. This table is the durable queue that survives both.
library;

import 'recipe.dart' show DarkroomWireFormatException;

/// How many times a job may be started before the start-up crash recovery
/// stops re-queueing it and marks it failed.
///
/// A job that kills the process on every attempt would otherwise be re-queued
/// forever, and each restart would take the app down with it.
const int kDarkroomJobMaxAttempts = 3;

/// Lifecycle state of a [DarkroomJob].
///
/// Stored as the lowercase wire string in `darkroom_jobs.state`, constrained by
/// a `CHECK` on the column.
///
/// Legal transitions (enforced by [canTransitionTo] and by every
/// [DarkroomJobsDao] write):
///
/// ```text
///   queued  -> running | cancelled
///   running -> done | failed | cancelled | queued
///   done / failed / cancelled -> (terminal)
/// ```
///
/// `running -> queued` is the interruption edge, and only these two take it:
///
///   - the start-up crash recovery, for a pass still marked `running` when the
///     process starts: it belongs to a process that died, and the re-queue
///     charges the attempt it spent (a delivery is ended instead);
///   - an orderly shutdown, through `DarkroomJobsDao.releaseForOrderlyStop`,
///     which hands the row back BEFORE the process exits and returns the start
///     it took, because a polite stop spends no attempt.
///
/// Nothing else may take that edge.
enum DarkroomJobState {
  /// Waiting for the coordinator to pick it up.
  queued,

  /// A live executor holds this job.
  running,

  /// Stopped on request before completing.
  cancelled,

  /// Completed; its artifacts exist.
  done,

  /// Stopped by an error; `error_text` says which.
  failed;

  /// The lowercase wire string stored in the DB.
  String get wire => name;

  /// True for a state no further transition leaves.
  bool get isTerminal =>
      this == DarkroomJobState.done ||
      this == DarkroomJobState.failed ||
      this == DarkroomJobState.cancelled;

  /// Whether [next] is a legal successor of this state.
  bool canTransitionTo(DarkroomJobState next) {
    switch (this) {
      case DarkroomJobState.queued:
        return next == DarkroomJobState.running ||
            next == DarkroomJobState.cancelled;
      case DarkroomJobState.running:
        return next != DarkroomJobState.running;
      case DarkroomJobState.cancelled:
      case DarkroomJobState.done:
      case DarkroomJobState.failed:
        return false;
    }
  }

  /// Parse a stored state string.
  ///
  /// Throws [DarkroomWireFormatException] on any value this app could not have
  /// written. Defaulting here would let a `failed` row read back as `queued`
  /// and re-run work that already lost its data.
  static DarkroomJobState fromWire(String? value) {
    switch (value) {
      case 'queued':
        return DarkroomJobState.queued;
      case 'running':
        return DarkroomJobState.running;
      case 'cancelled':
        return DarkroomJobState.cancelled;
      case 'done':
        return DarkroomJobState.done;
      case 'failed':
        return DarkroomJobState.failed;
      default:
        throw DarkroomWireFormatException('darkroom_jobs.state', value);
    }
  }
}

/// What a [DarkroomJob] is.
///
/// Stored as the wire string in `darkroom_jobs.kind`, constrained by a `CHECK`
/// on the column. Each kind has its own rule for a row a dead process left
/// behind and for whether it rides a backup.
enum DarkroomJobKind {
  /// A pass queued by the dawn autopilot off a terminal run result. It fires
  /// the morning notification.
  dawn('dawn'),

  /// A pass queued by an operator ("process tonight now"). It sends no
  /// morning notification.
  manual('manual'),

  /// The delivery of a finished guided build. It carries no session and runs
  /// no draft pass; it keys the delivery journal so the retry sweep can finish
  /// an interrupted copy.
  delivery('delivery'),

  /// A master build, saved whole by its owner: the row's payload is the
  /// build's own record.
  build('build'),

  /// A night-end run, saved whole by its owner: the row's payload is the
  /// run's own record.
  nightEnd('night_end');

  const DarkroomJobKind(this.wire);

  /// The wire string stored in the DB.
  final String wire;

  /// Whether the job is a Darkroom pass over a session, which the dawn
  /// autopilot drains and the crash recovery re-queues.
  bool get isPass => switch (this) {
    dawn || manual => true,
    delivery || build || nightEnd => false,
  };

  /// Whether the job is saved whole by its owner ([DarkroomJobDocument]) and
  /// never moved through the queue's transitions. These are the rows a backup
  /// holds.
  bool get isDocument => switch (this) {
    build || nightEnd => true,
    dawn || manual || delivery => false,
  };

  /// Parse a stored kind string, throwing [DarkroomWireFormatException] on a
  /// value outside the column's `CHECK` constraint.
  static DarkroomJobKind fromWire(String? value) {
    for (final kind in values) {
      if (kind.wire == value) return kind;
    }
    throw DarkroomWireFormatException('darkroom_jobs.kind', value);
  }
}

/// A Darkroom job whose owner saves it whole: a master build or a night-end
/// run. [payload] is the owner's own record; the other fields are the row's
/// columns, which say what the job is to the readers of the queue.
class DarkroomJobDocument {
  const DarkroomJobDocument({
    required this.state,
    required this.createdAt,
    required this.payload,
    this.startedAt,
    this.finishedAt,
    this.note,
    this.errorText,
  });

  final DarkroomJobState state;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final String? note;
  final String? errorText;
  final Map<String, dynamic> payload;
}

/// A [DarkroomJobsDao] write was asked for a transition the state machine does
/// not allow.
class DarkroomJobTransitionException implements Exception {
  /// The job the write targeted.
  final int jobId;

  /// The state the row is actually in.
  final DarkroomJobState from;

  /// The state the caller asked for.
  final DarkroomJobState to;

  const DarkroomJobTransitionException(this.jobId, this.from, this.to);

  @override
  String toString() =>
      'Darkroom job $jobId cannot go ${from.wire} -> ${to.wire}';
}

/// Progress was reported for a job no executor is holding.
///
/// Progress means "this much of the work in flight is done"; a job that is
/// queued has none in flight, and a job that is terminal has a final answer a
/// late progress write must not overwrite.
class DarkroomJobNotRunningException implements Exception {
  /// The job the write targeted.
  final int jobId;

  /// The state the row is actually in.
  final DarkroomJobState state;

  const DarkroomJobNotRunningException(this.jobId, this.state);

  @override
  String toString() =>
      'Darkroom job $jobId is ${state.wire}, so it has no progress to report';
}

/// A [DarkroomJobsDao] write named a job id that no longer has a row.
class DarkroomJobMissingException implements Exception {
  final int jobId;

  const DarkroomJobMissingException(this.jobId);

  @override
  String toString() => 'Darkroom job $jobId does not exist';
}

/// One durable Darkroom job: what to process, how far it got, and how it ended.
class DarkroomJob {
  /// DB primary key (`darkroom_jobs.id`). Null for an unsaved record.
  final int? id;

  /// The `imaging_sessions.id` whose night this job processes, or null for a
  /// job queued outside a session. `ON DELETE CASCADE` — a job is a per-session
  /// work item and has nothing to process once its session is gone.
  final int? sessionId;

  final DarkroomJobKind kind;

  final DarkroomJobState state;

  /// Fraction complete in `0.0 .. 1.0`. Advances only while [state] is
  /// [DarkroomJobState.running]; a terminal state leaves it at the last value
  /// reported, so a failure records how far it got.
  final double progress;

  /// The most recent human-readable statement about this job: the current step
  /// while it runs, and the recovery note after an start-up crash reset. Null
  /// until something is worth saying.
  final String? note;

  /// Why the job failed, or null. Set only alongside
  /// [DarkroomJobState.failed] / [DarkroomJobState.cancelled].
  final String? errorText;

  /// How many times this job has been started. Incremented on each transition
  /// into [DarkroomJobState.running], including a restart after crash
  /// recovery, so a job that kills the process is not re-queued forever.
  final int attempts;

  /// When the job was queued (UTC).
  final DateTime createdAt;

  /// When the job most recently started running (UTC), or null while queued.
  final DateTime? startedAt;

  /// When the job reached a terminal state (UTC), or null before then.
  final DateTime? finishedAt;

  const DarkroomJob({
    this.id,
    this.sessionId,
    required this.kind,
    required this.state,
    required this.progress,
    this.note,
    this.errorText,
    required this.attempts,
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
  });

  /// True for a state no further transition leaves.
  bool get isTerminal => state.isTerminal;

  DarkroomJob copyWith({
    int? id,
    int? sessionId,
    DarkroomJobKind? kind,
    DarkroomJobState? state,
    double? progress,
    String? note,
    String? errorText,
    int? attempts,
    DateTime? createdAt,
    DateTime? startedAt,
    DateTime? finishedAt,
  }) {
    return DarkroomJob(
      id: id ?? this.id,
      sessionId: sessionId ?? this.sessionId,
      kind: kind ?? this.kind,
      state: state ?? this.state,
      progress: progress ?? this.progress,
      note: note ?? this.note,
      errorText: errorText ?? this.errorText,
      attempts: attempts ?? this.attempts,
      createdAt: createdAt ?? this.createdAt,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
    );
  }

  @override
  String toString() =>
      'DarkroomJob(id=$id, session=$sessionId, ${kind.wire}, '
      '${state.wire}, ${(progress * 100).toStringAsFixed(0)}%, '
      'attempts=$attempts)';
}
