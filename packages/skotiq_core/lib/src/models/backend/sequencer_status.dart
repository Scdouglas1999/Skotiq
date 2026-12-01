/// Sequencer status and checkpoint types.
library;

import 'package:skotiq_remote_protocol/wire.dart'
    show WireTime, parseWireTime, tryParseWireTime;

/// The native executor's state as its status names it (`ExecutorState` in
/// the sequencer, spelled by the bridge's `SequencerState`).
enum NativeRunState {
  idle,
  running,
  paused,
  stopping,
  cancelled,
  completed,
  failed,
  recovering,

  /// A word this build does not know.
  unknown;

  /// The state [wire] names, read case-insensitively.
  static NativeRunState parse(String wire) {
    final word = wire.toLowerCase();
    for (final state in values) {
      if (state != unknown && state.name == word) return state;
    }
    return unknown;
  }

  /// The run is over and no longer drives the rig. An unknown state is not:
  /// a state added later keeps a caller waiting rather than tearing down.
  bool get isTerminal => switch (this) {
    idle || completed || failed || cancelled => true,
    _ => false,
  };

  /// A run may be in flight: anything but a terminal state, an unknown one
  /// included, so a caller deciding whether to act on the rig errs toward
  /// leaving a run alone.
  bool get mayBeInFlight => !isTerminal;

  /// A run is known to be in flight: under way or stopping (the native
  /// `ExecutorState::is_in_flight`).
  bool get isInFlight => switch (this) {
    running || paused || stopping || recovering => true,
    _ => false,
  };
}

class SequencerStatus {
  /// Current state as the native executor names it; see [runState].
  final String state;

  /// ID of the currently executing node
  final String? currentNodeId;

  /// Human-readable name of the current node
  final String? currentNodeName;

  /// Overall progress (0.0 to 1.0); null for a rig that has not run.
  final double? progress;

  final String? message;

  /// The host's live run vitals, which a slave's Session Vitals tile shows;
  /// null when no run is active or the host sent none.
  final SequencerRunVitals? runVitals;

  /// Why guiding is stopped or held, as the host's guider names it
  /// (`tracking_limit_hold`, `meridian_flip`, ...); null while guiding runs.
  final String? guidingStopReason;

  /// A manual action holds the run paused: only its own release resumes or
  /// skips it.
  final bool heldByAction;

  const SequencerStatus({
    required this.state,
    this.currentNodeId,
    this.currentNodeName,
    this.progress,
    this.message,
    this.runVitals,
    this.guidingStopReason,
    this.heldByAction = false,
  });

  /// A host's `GET /api/sequencer/status` body. A host that names no state
  /// has no run: it reads as idle.
  factory SequencerStatus.fromJson(Map<String, dynamic> json) {
    return SequencerStatus(
      state: json['state'] as String? ?? 'Idle',
      currentNodeId: json['currentNodeId'] as String?,
      currentNodeName: json['currentNodeName'] as String?,
      progress: (json['progress'] as num?)?.toDouble(),
      message: json['message'] as String?,
      runVitals: json['runVitals'] is Map<String, dynamic>
          ? SequencerRunVitals.fromJson(
              json['runVitals'] as Map<String, dynamic>,
            )
          : null,
      guidingStopReason: json['guidingStopReason'] as String?,
      heldByAction: json['heldByAction'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'state': state,
    'currentNodeId': currentNodeId,
    'currentNodeName': currentNodeName,
    'progress': progress,
    'message': message,
    if (runVitals != null) 'runVitals': runVitals!.toJson(),
    'guidingStopReason': guidingStopReason,
    'heldByAction': heldByAction,
  };

  NativeRunState get runState => NativeRunState.parse(state);

  bool get isRunning => state == 'running';

  bool get isPaused => state == 'paused';

  bool get isIdle => state == 'idle';
}

/// The counters of the master's in-flight `SequenceRunStats` that a slave's
/// Session Vitals tile and warnings panel read.
class SequencerRunVitals {
  final DateTime startTime;
  final DateTime? endTime;
  final int framesCaptured;
  final int framesRejected;
  final double integrationSecs;
  final int triggerFires;
  final int autofocusRuns;
  final int meridianFlips;
  final int ditherCount;
  final List<String> warningMessages;

  /// Errors recorded against the live run, so a remote/headless operator sees
  /// a failure (a meridian flip, say) before the terminal event rather than
  /// reading the run as healthy. Empty when the run has recorded none.
  final List<String> errorMessages;

  /// The directory this run's rejected frames are being moved into, or null
  /// until one is rejected. A remote operator watching a reject storm needs
  /// the path to the files, not just the count.
  final String? rejectFolder;

  /// Why this run ended badly, or null while it is healthy — the first real
  /// fault, never a teardown step the cancellation cascade tripped over.
  /// The whole cascade is in [errorMessages], in the order it happened.
  final String? terminalCause;

  const SequencerRunVitals({
    required this.startTime,
    this.endTime,
    required this.framesCaptured,
    required this.framesRejected,
    required this.integrationSecs,
    required this.triggerFires,
    required this.autofocusRuns,
    required this.meridianFlips,
    required this.ditherCount,
    this.warningMessages = const [],
    this.errorMessages = const [],
    this.rejectFolder,
    this.terminalCause,
  });

  factory SequencerRunVitals.fromJson(Map<String, dynamic> json) {
    return SequencerRunVitals(
      startTime:
          tryParseWireTime(json['startTime'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      endTime: json['endTime'] is String
          ? tryParseWireTime(json['endTime'] as String)
          : null,
      framesCaptured: (json['framesCaptured'] as num?)?.toInt() ?? 0,
      framesRejected: (json['framesRejected'] as num?)?.toInt() ?? 0,
      integrationSecs: (json['integrationSecs'] as num?)?.toDouble() ?? 0.0,
      triggerFires: (json['triggerFires'] as num?)?.toInt() ?? 0,
      autofocusRuns: (json['autofocusRuns'] as num?)?.toInt() ?? 0,
      meridianFlips: (json['meridianFlips'] as num?)?.toInt() ?? 0,
      ditherCount: (json['ditherCount'] as num?)?.toInt() ?? 0,
      warningMessages:
          (json['warningMessages'] as List<dynamic>?)?.cast<String>() ??
          const [],
      errorMessages:
          (json['errorMessages'] as List<dynamic>?)?.cast<String>() ?? const [],
      rejectFolder: json['rejectFolder'] as String?,
      terminalCause: json['terminalCause'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'startTime': startTime.toWireTime(),
    if (endTime != null) 'endTime': endTime!.toWireTime(),
    'framesCaptured': framesCaptured,
    'framesRejected': framesRejected,
    'integrationSecs': integrationSecs,
    'triggerFires': triggerFires,
    'autofocusRuns': autofocusRuns,
    'meridianFlips': meridianFlips,
    'ditherCount': ditherCount,
    'warningMessages': warningMessages,
    'errorMessages': errorMessages,
    if (rejectFolder != null) 'rejectFolder': rejectFolder,
    if (terminalCause != null) 'terminalCause': terminalCause,
  };
}

/// Checkpoint information for crash recovery
/// What a checkpointed plan images.
enum CheckpointRunKind {
  sequence('sequence'),

  /// A target of the plan is a mosaic panel.
  mosaic('mosaic');

  const CheckpointRunKind(this.wireName);

  final String wireName;

  /// The kind named [wire]; a plain sequence for a name this build does not
  /// know or a host that does not send one.
  static CheckpointRunKind fromWire(String? wire) => switch (wire) {
    'mosaic' => mosaic,
    _ => sequence,
  };
}

class CheckpointInfo {
  final String sequenceName;

  final DateTime timestamp;

  /// Number of exposures completed before checkpoint
  final int completedExposures;

  /// Total integration time completed in seconds
  final double completedIntegrationSecs;

  final bool canResume;

  /// Age of the checkpoint in seconds
  final int ageSeconds;

  /// How the run ended when it ended on its own terms: "stopped" (by the
  /// operator), "failed" or "ended_early" (a trigger put the rig away). Null
  /// when the app died under the run.
  final String? ended;

  /// Frames each exposure step of the plan already has, by node id: every
  /// loop pass and every earlier run of it. Empty when the checkpoint has
  /// none.
  final Map<String, int> framesDoneByStep;

  /// Frames each Smart Exposure step of the plan already has, by node id and
  /// then filter name. A step that finished all its filters has no entry.
  final Map<String, Map<String, int>> filterFramesDoneByStep;

  /// The `sequence_runs` row of the run the checkpoint was saved from. Null
  /// for a checkpoint written before it was recorded.
  final int? sequenceRunId;

  /// The `imaging_sessions` row that run filed its frames in. Null for a
  /// checkpoint written before it was recorded.
  final int? imagingSessionId;

  /// What the checkpointed plan images, read from the plan.
  final CheckpointRunKind kind;

  const CheckpointInfo({
    required this.sequenceName,
    required this.timestamp,
    required this.completedExposures,
    required this.completedIntegrationSecs,
    required this.canResume,
    required this.ageSeconds,
    this.ended,
    this.framesDoneByStep = const {},
    this.filterFramesDoneByStep = const {},
    this.sequenceRunId,
    this.imagingSessionId,
    this.kind = CheckpointRunKind.sequence,
  });

  /// Whether the app died under the run: the only run that was interrupted.
  /// A stopped, failed or ended-early run keeps its checkpoint to be continued
  /// but was not interrupted.
  bool get wasInterrupted => ended == null;

  factory CheckpointInfo.fromJson(Map<String, dynamic> json) {
    return CheckpointInfo(
      sequenceName: json['sequenceName'] as String,
      timestamp: parseWireTime(json['timestamp'] as String),
      completedExposures: json['completedExposures'] as int,
      completedIntegrationSecs: (json['completedIntegrationSecs'] as num)
          .toDouble(),
      canResume: json['canResume'] as bool,
      ageSeconds: json['ageSeconds'] as int,
      ended: json['ended'] as String?,
      framesDoneByStep: {
        for (final MapEntry(:key, :value)
            in ((json['framesDoneByStep'] as Map?) ?? const {}).entries)
          key as String: (value as num).toInt(),
      },
      filterFramesDoneByStep: {
        for (final MapEntry(:key, :value)
            in ((json['filterFramesDoneByStep'] as Map?) ?? const {}).entries)
          key as String: {
            for (final MapEntry(key: filter, value: frames)
                in (value as Map).entries)
              filter as String: (frames as num).toInt(),
          },
      },
      sequenceRunId: json['sequenceRunId'] as int?,
      imagingSessionId: json['imagingSessionId'] as int?,
      kind: CheckpointRunKind.fromWire(json['kind'] as String?),
    );
  }

  Map<String, dynamic> toJson() => {
    'sequenceName': sequenceName,
    'timestamp': timestamp.toWireTime(),
    'completedExposures': completedExposures,
    'completedIntegrationSecs': completedIntegrationSecs,
    'canResume': canResume,
    'ageSeconds': ageSeconds,
    if (ended != null) 'ended': ended,
    'framesDoneByStep': framesDoneByStep,
    'filterFramesDoneByStep': filterFramesDoneByStep,
    if (sequenceRunId != null) 'sequenceRunId': sequenceRunId,
    if (imagingSessionId != null) 'imagingSessionId': imagingSessionId,
    'kind': kind.wireName,
  };

  String get ageString {
    if (ageSeconds < 60) return '${ageSeconds}s ago';
    if (ageSeconds < 3600) return '${ageSeconds ~/ 60}m ago';
    if (ageSeconds < 86400) return '${ageSeconds ~/ 3600}h ago';
    return '${ageSeconds ~/ 86400}d ago';
  }
}
