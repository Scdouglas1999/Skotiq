import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/backend/sequencer_status.dart' show CheckpointInfo;
import '../../models/sequence/instruction_progress_detail.dart';
import '../../models/imaging/imaging_models.dart' show FrameType;
import '../../models/sequence/sequence_models.dart';
import '../backend_provider.dart';
import '../sequence_stats_provider.dart'
    show CompletedImagingRun, SequenceRunStats;
import '../../models/sequence/terminal_run_result.dart'
    show SequenceTerminalRunResult;
import 'last_ended_run.dart' show LastEndedRun;
import 'node_exposure_tally.dart' show NodeExposureTally;
import '../../models/sequence/run_stop_classification.dart'
    show SequenceStopDecision;
import 'sequence_selection.dart' show currentSequenceProvider;
import 'package:skotiq_bridge/events.dart'
    show InstructionProgressDetail, InstructionProgressDetail_FlipHold;

const Object _keep = Object();

/// Everything the app knows about the sequence run: the one under way, or the
/// last one, on the imaging host.
///
/// One value with one writer, [RunRecordNotifier]. On the host it is written
/// from the run's event stream and by the executor's own transaction steps; on
/// a linked client by the mirror of the host's record. Everything else reads a
/// narrow view of it (`sequenceExecutionStateProvider`,
/// `sequenceProgressProvider`, `nodeExposureTallyProvider` and the rest), each
/// a `select` of one field, so a listener hears every change of its field as
/// it is written and nothing else. A test seeds a run by overriding
/// [runRecordProvider] with a notifier built from a record.
@immutable
class RunRecord {
  const RunRecord({
    this.lifecycle = SequenceExecutionState.idle,
    this.launching = false,
    this.progress = const SequenceProgress(),
    this.tally = const {},
    this.framesDoneBeforeRun = const {},
    this.filterFramesDoneBeforeRun = const {},
    this.restoredCheckpoint,
    this.runId,
    this.stats,
    this.stopEvidence,
    this.startedAt,
    this.lastEnded,
    this.terminal,
    this.terminalFromHost = false,
    this.completedImagingRun,
    this.calibrationOnly = false,
    this.heldByAction = false,
    this.pauseReason,
    this.endNote,
  });

  /// Where the run stands. The only lifecycle value; [progress] carries a copy
  /// in its `state` for the surfaces that show progress.
  final SequenceExecutionState lifecycle;

  /// A start or checkpoint restore is being admitted. The lifecycle can still
  /// read idle then, while settings and pre-flight are awaited.
  final bool launching;

  /// Counters, the current step and per-step status. `progress.state` is the
  /// phase the progress surfaces show: [lifecycle], except while a recovery is
  /// in flight, when it is the recovery's phase.
  final SequenceProgress progress;

  /// Frames captured and planned per exposure step, by node id.
  final Map<String, NodeExposureTally> tally;

  /// Frames each exposure step had before this run, by node id: the
  /// checkpoint's counts when the run continues one, empty for a fresh run.
  final Map<String, int> framesDoneBeforeRun;

  /// Frames each Smart Exposure step had before this run, by node id and
  /// then filter name, as [framesDoneBeforeRun] has them for exposure steps.
  final Map<String, Map<String, int>> filterFramesDoneBeforeRun;

  /// The checkpoint a restore prepared and the next Start will continue.
  final CheckpointInfo? restoredCheckpoint;

  /// The `sequence_runs` row of the run the local executor owns; null on a
  /// linked client and between runs.
  final int? runId;

  /// The run's live statistics; kept after the run ends for the report.
  final SequenceRunStats? stats;

  /// Who ended the run, as the last authorship row on the wire named them.
  final SequenceStopDecision? stopEvidence;

  /// When the current or last run started, as the host saw it.
  final DateTime? startedAt;

  /// The last run that ended this session; cleared when the next one starts.
  final LastEndedRun? lastEnded;

  /// The last fully finalized run: how it ended and the ids it owned. On a
  /// linked client it is the host's ([terminalFromHost]).
  final SequenceTerminalRunResult? terminal;

  /// [terminal] came from the host's record rather than from a run this app
  /// finalized, so nothing here must react to it as to its own run ending.
  final bool terminalFromHost;

  /// The last imaging run, kept when a calibration run replaces the live one.
  final CompletedImagingRun? completedImagingRun;

  /// The current or last run's plan only takes calibration frames, as the
  /// host's sequencer judged it when the run started.
  final bool calibrationOnly;

  /// A manual action holds the run paused, as the run's host publishes it:
  /// only the action's own release resumes or skips it, whichever window or
  /// client runs the action.
  final bool heldByAction;

  /// Why the run last paused, in the host's words ("Paused: Guide Star Lost
  /// fired"); null when its cause gave none. Kept apart from the progress
  /// message, which the step in flight goes on rewriting after the pause.
  /// Read it through `runPauseReasonProvider`, which keeps it to a paused
  /// run.
  final String? pauseReason;

  /// What the run's end is doing or did, in the host's words ("Ending the
  /// run: finishing the plate solves of the last 8 frames", "Guiding stopped
  /// because the run failed"); null until the run starts ending. Cleared when
  /// the next run starts.
  final String? endNote;

  RunRecord copyWith({
    SequenceExecutionState? lifecycle,
    bool? launching,
    SequenceProgress? progress,
    Map<String, NodeExposureTally>? tally,
    Map<String, int>? framesDoneBeforeRun,
    Map<String, Map<String, int>>? filterFramesDoneBeforeRun,
    Object? restoredCheckpoint = _keep,
    Object? runId = _keep,
    Object? stats = _keep,
    Object? stopEvidence = _keep,
    Object? startedAt = _keep,
    Object? lastEnded = _keep,
    Object? terminal = _keep,
    bool? terminalFromHost,
    Object? completedImagingRun = _keep,
    bool? calibrationOnly,
    bool? heldByAction,
    Object? pauseReason = _keep,
    Object? endNote = _keep,
  }) {
    T? pick<T>(Object? value, T? current) =>
        identical(value, _keep) ? current : value as T?;
    return RunRecord(
      lifecycle: lifecycle ?? this.lifecycle,
      launching: launching ?? this.launching,
      progress: progress ?? this.progress,
      tally: tally ?? this.tally,
      framesDoneBeforeRun: framesDoneBeforeRun ?? this.framesDoneBeforeRun,
      filterFramesDoneBeforeRun:
          filterFramesDoneBeforeRun ?? this.filterFramesDoneBeforeRun,
      restoredCheckpoint: pick(restoredCheckpoint, this.restoredCheckpoint),
      runId: pick(runId, this.runId),
      stats: pick(stats, this.stats),
      stopEvidence: pick(stopEvidence, this.stopEvidence),
      startedAt: pick(startedAt, this.startedAt),
      lastEnded: pick(lastEnded, this.lastEnded),
      terminal: pick(terminal, this.terminal),
      terminalFromHost: terminalFromHost ?? this.terminalFromHost,
      completedImagingRun: pick(completedImagingRun, this.completedImagingRun),
      calibrationOnly: calibrationOnly ?? this.calibrationOnly,
      heldByAction: heldByAction ?? this.heldByAction,
      pauseReason: pick(pauseReason, this.pauseReason),
      endNote: pick(endNote, this.endNote),
    );
  }
}

/// The lifecycle a host's sequencer state string stands for. A host in
/// recovery reads as paused on a client, which cannot act on the recovery.
SequenceExecutionState lifecycleOfHostState(String rawState) =>
    switch (rawState.toLowerCase()) {
      'running' => SequenceExecutionState.running,
      'paused' || 'recovering' => SequenceExecutionState.paused,
      'stopping' => SequenceExecutionState.stopping,
      'completed' => SequenceExecutionState.completed,
      'failed' || 'error' => SequenceExecutionState.failed,
      _ => SequenceExecutionState.idle,
    };

final runRecordProvider = StateNotifierProvider<RunRecordNotifier, RunRecord>(
  RunRecordNotifier.new,
);

/// The writer of [RunRecord].
///
/// On the host the callers are the event fold (`foldRunEvent`) and
/// `SequenceExecutor`'s run transaction. On a linked client they are the two
/// runtime-mirror channels (`mirrorHostProgress`, `mirrorHostTally`,
/// `mirrorHostRunRecord`).
/// Recovery shows its phase through `showPhase`. Nothing else writes run
/// state.
class RunRecordNotifier extends StateNotifier<RunRecord> {
  /// [_ref] is absent only for a notifier a test builds on its own; a test
  /// may also start it from [initial].
  RunRecordNotifier([this._ref, RunRecord initial = const RunRecord()])
    : super(initial);

  final Ref? _ref;

  /// The record as it stands, for the writers that fold onto it.
  RunRecord get record => state;

  bool _eventFoldClaimed = false;

  /// Whether the executor attached to the run is folding its events. Each
  /// sequencer event is folded onto the record once: by the executor's handler
  /// while it holds this claim, by the always-on pump otherwise.
  bool get eventFoldClaimed => _eventFoldClaimed;

  void claimEventFold() => _eventFoldClaimed = true;

  void releaseEventFold() => _eventFoldClaimed = false;

  /// Seed the record in a test.
  @visibleForTesting
  void seed(RunRecord Function(RunRecord record) change) =>
      state = change(state);

  // Lifecycle.

  /// Move the run to [next]. The progress phase moves with it. Leaving the
  /// settled states stamps when the run started; returning to them, through
  /// whatever ending (a failed stop or cleanup included), stamps which plan
  /// just ended.
  ///
  /// A stopped or dawn-ended run settles in the same `idle` as a plan that
  /// never ran; `lastEnded` is what tells them apart, so the night keeps its
  /// results until the next start.
  void setLifecycle(SequenceExecutionState next) {
    final previous = state.lifecycle;
    var record = state.copyWith(
      lifecycle: next,
      progress: state.progress.state == next
          ? null
          : state.progress.copyWith(state: next),
    );
    // A linked client follows the host's record (the runRecord channel): the
    // host saw the run start and end, this client may not have.
    final ref = _ref;
    if (previous != next && ref != null && !ref.read(isRemoteModeProvider)) {
      if (next.isBusy && previous.canStart) {
        record = record.copyWith(lastEnded: null, startedAt: DateTime.now());
      } else if (previous.isBusy && next.canStart) {
        final sequenceId = ref.read(currentSequenceProvider)?.id;
        if (sequenceId != null) {
          record = record.copyWith(
            lastEnded: LastEndedRun(
              sequenceId: sequenceId,
              endedAt: DateTime.now(),
            ),
          );
        }
      }
    }
    state = record;
  }

  /// Show [phase] on the progress surfaces without moving the lifecycle: a
  /// recovery in flight, whose start and end the executor does not decide.
  void showPhase(SequenceExecutionState phase) {
    if (state.progress.state == phase) return;
    state = state.copyWith(progress: state.progress.copyWith(state: phase));
  }

  void setLaunching(bool launching) {
    if (state.launching == launching) return;
    state = state.copyWith(launching: launching);
  }

  /// Forget the outgoing host's progress when the imaging host changes.
  void resetForHostChange() {
    resetProgress();
    setLifecycle(SequenceExecutionState.idle);
  }

  // Progress.

  // A null argument leaves the field alone, so the next `SequenceProgress` is
  // rebuilt explicitly: the generated copyWith reads null as "clear" on a
  // nullable field.
  void updateProgress({
    String? currentNodeId,
    String? currentNodeName,
    NodeStatus? currentNodeStatus,
    int? completedExposures,
    double? completedIntegrationSecs,
    double? elapsedSecs,
    double? estimatedRemainingSecs,
    String? currentTarget,
    String? currentFilter,
    String? message,
    bool messageIsFrameCount = false,
  }) {
    final current = state.progress;
    _setProgress(
      SequenceProgress(
        state: current.state,
        currentNodeId: currentNodeId ?? current.currentNodeId,
        currentNodeName: currentNodeName ?? current.currentNodeName,
        currentNodeStatus: currentNodeStatus ?? current.currentNodeStatus,
        totalExposures: current.totalExposures,
        completedExposures: completedExposures ?? current.completedExposures,
        totalIntegrationSecs: current.totalIntegrationSecs,
        completedIntegrationSecs:
            completedIntegrationSecs ?? current.completedIntegrationSecs,
        elapsedSecs: elapsedSecs ?? current.elapsedSecs,
        estimatedRemainingSecs:
            estimatedRemainingSecs ?? current.estimatedRemainingSecs,
        currentTarget: currentTarget ?? current.currentTarget,
        currentFilter: currentFilter ?? current.currentFilter,
        currentFrameType: current.currentFrameType,
        message: message ?? current.message,
        messageIsFrameCount: message != null
            ? messageIsFrameCount
            : current.messageIsFrameCount,
        nodeStatuses: current.nodeStatuses,
        nodeProgressPercent: current.nodeProgressPercent,
        nodeProgressDetail: current.nodeProgressDetail,
        nodeProgressStructuredDetail: current.nodeProgressStructuredDetail,
        nodeLatestReport: current.nodeLatestReport,
      ),
    );
  }

  /// Clears the run's line while it still reads [message].
  void clearMessage(String message) {
    final current = state.progress;
    if (current.message != message) return;
    _setProgress(current.copyWith(message: null, messageIsFrameCount: false));
  }

  /// A step started, taking [frameType] frames (null for a step that takes
  /// none).
  void beginStep(
    String nodeId,
    String nodeName,
    String? nodeType,
    FrameType? frameType,
  ) {
    updateProgress(
      currentNodeId: nodeId,
      currentNodeName: nodeName,
      currentNodeStatus: NodeStatus.running,
    );
    _setProgress(
      state.progress.copyWith(
        currentNodeType: nodeType,
        currentFrameType: frameType,
      ),
    );
    updateNodeStatus(nodeId, NodeStatus.running);
  }

  void updateNodeStatus(String nodeId, NodeStatus status) {
    _setProgress(
      state.progress.copyWith(
        nodeStatuses: {...state.progress.nodeStatuses, nodeId: status},
      ),
    );
  }

  void updateNodeProgress(
    String nodeId,
    double progressPercent,
    String detail,
  ) {
    final progress = state.progress;
    _setProgress(
      progress.copyWith(
        nodeProgressPercent: {
          ...progress.nodeProgressPercent,
          nodeId: progressPercent,
        },
        nodeProgressDetail: {...progress.nodeProgressDetail, nodeId: detail},
      ),
    );
  }

  /// Words the app writes against a node (an error, a status it does not
  /// know). They replace the node's line; a reading the node reported last is
  /// no longer what its line says, so its latest report becomes words too.
  /// A hold or wait the node reported stays its latest report.
  void updateNodeWords(String nodeId, double progressPercent, String words) {
    final progress = state.progress;
    final latest = progress.nodeLatestReport[nodeId];
    _setProgress(
      progress.copyWith(
        nodeProgressPercent: {
          ...progress.nodeProgressPercent,
          nodeId: progressPercent,
        },
        nodeProgressDetail: {...progress.nodeProgressDetail, nodeId: words},
        nodeLatestReport: latest != null && latest.isReading
            ? {
                ...progress.nodeLatestReport,
                nodeId: const InstructionProgressDetail.generic(),
              }
            : progress.nodeLatestReport,
      ),
    );
  }

  void updateNodeStructuredProgress(
    String nodeId,
    double progressPercent,
    InstructionProgressDetail detail,
  ) {
    final progress = state.progress;
    final report = detail;
    // A step's words between two readings (an autofocus moving to its next
    // point, a hold) are not a reading; the node keeps its last reading until
    // the next.
    final previous = progress.nodeProgressStructuredDetail[nodeId];
    if (previous != null && !detail.isReading) {
      detail = previous;
    }
    _setProgress(
      progress.copyWith(
        nodeProgressPercent: {
          ...progress.nodeProgressPercent,
          nodeId: progressPercent,
        },
        nodeProgressStructuredDetail: {
          ...progress.nodeProgressStructuredDetail,
          nodeId: detail,
        },
        nodeLatestReport: {...progress.nodeLatestReport, nodeId: report},
      ),
    );
  }

  /// The meridian flip is over: no step waits for it any more.
  void endFlipHolds() {
    final reports = state.progress.nodeLatestReport;
    if (!reports.values.any((r) => r is InstructionProgressDetail_FlipHold))
      return;
    _setProgress(
      state.progress.copyWith(
        nodeLatestReport: {
          for (final e in reports.entries)
            if (e.value is! InstructionProgressDetail_FlipHold) e.key: e.value,
        },
      ),
    );
  }

  /// Set the run's denominators. [totalIntegrationSecs] is passed only when a
  /// real value is known: the native `Progress` event carries a frame count
  /// and no integration total, and its absent value must not replace the total
  /// the executor seeded from the sequence at start.
  void setTotals(int totalExposures, [double? totalIntegrationSecs]) {
    _setProgress(
      state.progress.copyWith(
        totalExposures: totalExposures,
        totalIntegrationSecs:
            totalIntegrationSecs ?? state.progress.totalIntegrationSecs,
      ),
    );
  }

  /// Add one completed frame's shutter time to the run's integration total.
  void addCompletedIntegration(double durationSecs) {
    _setProgress(
      state.progress.copyWith(
        completedIntegrationSecs:
            state.progress.completedIntegrationSecs + durationSecs,
      ),
    );
  }

  /// Clear the run's progress. The lifecycle is left alone; `progress.state`
  /// reads idle until the next lifecycle write.
  void resetProgress() => _setProgress(const SequenceProgress());

  void _setProgress(SequenceProgress progress) =>
      state = state.copyWith(progress: progress);

  // Per-step frame tally.

  /// A fresh pass over [nodeId]: a loop's next iteration, or a new run. The
  /// previous pass's frames are no longer this step's.
  void startNode(String nodeId) {
    if (!state.tally.containsKey(nodeId)) return;
    state = state.copyWith(tally: {...state.tally}..remove(nodeId));
  }

  /// Record that [nodeId] has captured [captured] of [planned] frames.
  ///
  /// Monotonic within a pass: an out-of-order or repeated sighting must never
  /// walk the count backwards.
  ///
  /// [nodeId] must be the id the event named. `ExposureStarted` and
  /// `ExposureCompleted` carry no node id, and at a burst boundary the current
  /// node has already advanced to the next one, so crediting the current node
  /// would join by position with the right id sitting in the other event.
  void recordFrames(
    String nodeId, {
    required int captured,
    required int planned,
  }) {
    if (nodeId.isEmpty || captured < 0 || planned <= 0) return;
    final current = state.tally[nodeId];
    if (current?.byFilter case final byFilter?) {
      // A Smart Exposure's burst: its frames so far on top of the step's
      // count, until the step reports the burst in its own count.
      final total = byFilter.values.fold(0, (sum, n) => sum + n) + captured;
      if (total <= current!.captured) return;
      state = state.copyWith(
        tally: {
          ...state.tally,
          nodeId: NodeExposureTally(
            captured: total,
            planned: 0,
            byFilter: byFilter,
          ),
        },
      );
      return;
    }
    final nextCaptured = current == null || captured > current.captured
        ? captured
        : current.captured;
    if (current != null &&
        current.captured == nextCaptured &&
        current.planned == planned) {
      return;
    }
    state = state.copyWith(
      tally: {
        ...state.tally,
        nodeId: NodeExposureTally(captured: nextCaptured, planned: planned),
      },
    );
  }

  /// Record that the Smart Exposure [nodeId] has taken [frames] in [filter].
  /// The step's count is the sum over its filters, with no total.
  void recordFilterFrames(
    String nodeId, {
    required String filter,
    required int frames,
  }) {
    if (nodeId.isEmpty || frames < 0) return;
    final byFilter = {...?state.tally[nodeId]?.byFilter};
    if ((byFilter[filter] ?? -1) >= frames) return;
    byFilter[filter] = frames;
    state = state.copyWith(
      tally: {
        ...state.tally,
        nodeId: NodeExposureTally(
          captured: byFilter.values.fold(0, (sum, n) => sum + n),
          planned: 0,
          byFilter: Map.unmodifiable(byFilter),
        ),
      },
    );
  }

  void resetTally() {
    if (state.tally.isEmpty) return;
    state = state.copyWith(tally: const {});
  }

  // The executor's run transaction.

  /// The frames the plan's steps had before this run: [frames] for exposure
  /// steps, [byFilter] for Smart Exposure steps. Empty maps for a fresh run.
  void setFramesDoneBeforeRun(
    Map<String, int> frames, {
    Map<String, Map<String, int>> byFilter = const {},
  }) => state = state.copyWith(
    framesDoneBeforeRun: frames,
    filterFramesDoneBeforeRun: byFilter,
  );

  void setRestoredCheckpoint(CheckpointInfo? info) =>
      state = state.copyWith(restoredCheckpoint: info);

  void setRunId(int? runId) => state = state.copyWith(runId: runId);

  void setStats(SequenceRunStats? stats) =>
      state = state.copyWith(stats: stats);

  /// Name who ended the run, or clear it (null) when a run starts, so one
  /// night's cause is never attached to the next one's stop.
  void setStopEvidence(SequenceStopDecision? decision) =>
      state = state.copyWith(stopEvidence: decision);

  void setCalibrationOnly(bool calibrationOnly) =>
      state = state.copyWith(calibrationOnly: calibrationOnly);

  /// Publish the result of a run this app finalized, or clear it (null) when
  /// the next run starts, so its end is seen as a change from nothing.
  void publishTerminal(SequenceTerminalRunResult? result) =>
      state = state.copyWith(terminal: result, terminalFromHost: false);

  void setCompletedImagingRun(CompletedImagingRun? run) =>
      state = state.copyWith(completedImagingRun: run);

  // The mirror of the host's record, on a linked client.

  /// Show the state the host answered a run command with, before the run
  /// channel next reports it.
  void mirrorHostState(String rawState) =>
      setLifecycle(lifecycleOfHostState(rawState));

  /// Show the host's run progress, its phase included.
  void mirrorHostProgress(SequenceProgress hostProgress) {
    setLifecycle(hostProgress.state);
    _setProgress(hostProgress);
  }

  /// Whether a manual action holds the run: from the host's own sequencer
  /// events on a host, from the host's record on a linked client.
  void setHeldByAction(bool held) {
    if (state.heldByAction != held) {
      state = state.copyWith(heldByAction: held);
    }
  }

  /// Why the run paused: from the host's own pause event on a host, from the
  /// host's record on a linked client.
  void setPauseReason(String? reason) {
    if (state.pauseReason != reason) {
      state = state.copyWith(pauseReason: reason);
    }
  }

  /// What the run's end is doing or did: from the host's own run events on a
  /// host, from the host's record on a linked client.
  void setEndNote(String? note) {
    if (state.endNote != note) {
      state = state.copyWith(endNote: note);
    }
  }

  void mirrorHostTally(Map<String, NodeExposureTally> hostTally) =>
      state = state.copyWith(
        tally: Map<String, NodeExposureTally>.unmodifiable(hostTally),
      );

  /// Show what the host remembers of the run that ended.
  void mirrorHostRunRecord({
    required SequenceTerminalRunResult? terminal,
    required CompletedImagingRun? completedImagingRun,
    required LastEndedRun? lastEnded,
    required DateTime? startedAt,
  }) {
    state = state.copyWith(
      terminal: terminal,
      terminalFromHost: true,
      completedImagingRun: completedImagingRun,
      lastEnded: lastEnded,
      startedAt: startedAt,
    );
  }
}
