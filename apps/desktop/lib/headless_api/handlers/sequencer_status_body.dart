/// The sequencer status block the host serves: the body of
/// `GET /api/sequencer/status`, read by linked clients
/// ([SequencerStatus.fromJson]) and the web dashboard, and the `sequencer`
/// block of `GET /api/run-watch/snapshot`, whose `progress` is the
/// executor's progress record instead.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

/// [status] as the native executor reported it, with what only the host's
/// providers know: the run's target, why guiding is held, whether a paused
/// step has finished and the live run vitals.
Map<String, Object?> sequencerStatusBody(
  ProviderContainer container,
  SequencerStatus status,
) {
  final progressRecord = container.read(sequenceProgressProvider);
  final guidingStopReason = container.read(guidingStopReasonProvider);
  final runVitals = _runVitals(container.read(liveSequenceStatsProvider));
  return {
    'state': status.state,
    // A watcher must never read an autofocus, a flip or a tracking-limit
    // hold as lost guiding. Null while guiding runs.
    'guidingStopReason': guidingStopReason,
    'guidingStopReasonText': guidingStopReasonText(guidingStopReason),
    'currentNodeId': status.currentNodeId,
    'currentNodeName': status.currentNodeName,
    // The run's target, null until a TargetHeader names one.
    'currentTarget': progressRecord.currentTarget,
    'progress': _publishedProgress(progressRecord, status),
    'message': status.message,
    // While paused: whether the step the run was in has finished, so a
    // client knows when the rig is free to act on. Null when not paused.
    'pausedIdle': container.read(pausedRunIdleProvider),
    // A manual action holds the run paused: Resume and Skip are refused
    // until the action releases it.
    'heldByAction': status.heldByAction,
    if (runVitals != null) 'runVitals': runVitals.toJson(),
  };
}

/// The run's completion fraction, or null on a rig no run has written
/// progress to: the native status starts every counter at zero, and zero of
/// zero planned is no measurement. A rig that has run keeps its real figure,
/// the 0.0 of a run's first instants included.
double? _publishedProgress(SequenceProgress record, SequencerStatus status) {
  if (record == const SequenceProgress()) return null;
  return status.progress;
}

/// The live run's counters, which a linked client's Session Vitals tile
/// shows (its own executor never runs); null when no run is active.
SequencerRunVitals? _runVitals(SequenceRunStats? stats) => stats == null
    ? null
    : SequencerRunVitals(
        startTime: stats.startTime,
        endTime: stats.endTime,
        framesCaptured: stats.framesCaptured,
        framesRejected: stats.framesRejected,
        integrationSecs: stats.integrationSecs,
        triggerFires: stats.triggerFires,
        autofocusRuns: stats.autofocusRuns,
        meridianFlips: stats.meridianFlips,
        ditherCount: stats.ditherCount,
        warningMessages: stats.warningMessages,
        errorMessages: stats.errorMessages,
        rejectFolder: stats.rejectFolder,
        terminalCause: stats.terminalCause,
      );
