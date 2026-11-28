import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/sequence/instruction_progress_detail.dart';
import '../../../models/imaging/imaging_models.dart' show FrameType;
import '../../../models/sequence/sequence_models.dart';
import '../../sequence/node_exposure_tally.dart';
import '../../sequence/run_record.dart';
import '../../sequence/sequence_progress.dart';
import '../../session_provider.dart';
import '../runtime_mirror_channel.dart';
import '../runtime_mirror_codec.dart';

typedef SequenceRunSnapshot = ({
  SequenceProgress progress,
  Map<String, NodeExposureTally> tally,
  SessionState session,
  bool heldByAction,
  String? pauseReason,
  String? endNote,
});

final _sequenceRunSnapshotProvider = Provider<SequenceRunSnapshot>(
  (ref) => (
    progress: ref.watch(sequenceProgressProvider),
    tally: ref.watch(nodeExposureTallyProvider),
    session: ref.watch(sessionStateProvider),
    heldByAction: ref.watch(runHeldByActionProvider),
    pauseReason: ref.watch(runPauseReasonProvider),
    endNote: ref.watch(runEndNoteProvider),
  ),
);

/// What the host's run executor knows about the run in progress: its phase,
/// the current step and what it reports, which steps finished and how, the
/// frame tallies per step, and the session counters.
///
/// The one source of a linked client's run progress: the client folds none of
/// the host's sequencer events into it and asks for no status per event.
class SequenceRunChannel extends RuntimeMirrorChannel<SequenceRunSnapshot> {
  const SequenceRunChannel();

  @override
  String get key => 'sequenceRun';

  @override
  get source => _sequenceRunSnapshotProvider;

  @override
  Duration get minInterval => const Duration(seconds: 1);

  @override
  Map<String, dynamic>? encode(SequenceRunSnapshot value) {
    final p = value.progress;
    final s = value.session;
    // Per-step percent and detail only for steps still running: finished
    // steps are read from their status, and the full maps grow all night.
    final running = {
      for (final e in p.nodeStatuses.entries)
        if (e.value == NodeStatus.running) e.key,
    };
    return {
      'progress': {
        'state': p.state.name,
        'currentNodeId': p.currentNodeId,
        'currentNodeName': p.currentNodeName,
        'currentNodeStatus': p.currentNodeStatus?.name,
        'totalExposures': p.totalExposures,
        'completedExposures': p.completedExposures,
        'totalIntegrationSecs': finiteOrNull(p.totalIntegrationSecs),
        'completedIntegrationSecs': finiteOrNull(p.completedIntegrationSecs),
        'elapsedSecs': finiteOrNull(p.elapsedSecs),
        'estimatedRemainingSecs': finiteOrNull(p.estimatedRemainingSecs),
        'currentTarget': p.currentTarget,
        'currentFilter': p.currentFilter,
        'currentFrameType': p.currentFrameType?.imageType,
        'message': p.message,
        'messageIsFrameCount': p.messageIsFrameCount,
        'nodeStatuses': {
          for (final e in p.nodeStatuses.entries) e.key: e.value.name,
        },
        'nodePercent': {
          for (final e in p.nodeProgressPercent.entries)
            if (running.contains(e.key) && finiteOrNull(e.value) != null)
              e.key: e.value,
        },
        'nodeDetail': {
          for (final e in p.nodeProgressDetail.entries)
            if (running.contains(e.key)) e.key: e.value,
        },
        'nodeStructuredDetail': _reportsJson(
          p.nodeProgressStructuredDetail,
          running,
        ),
        'nodeLatestReport': _reportsJson(p.nodeLatestReport, running),
      },
      'heldByAction': value.heldByAction,
      'pauseReason': value.pauseReason,
      'endNote': value.endNote,
      'tally': {
        for (final e in value.tally.entries)
          e.key: [e.value.captured, e.value.planned],
      },
      'session': {
        'isActive': s.isActive,
        'startTime': s.startTime?.toUtc().millisecondsSinceEpoch,
        'targetName': s.targetName,
        'targetRa': finiteOrNull(s.targetRa),
        'targetDec': finiteOrNull(s.targetDec),
        'totalExposures': s.totalExposures,
        'completedExposures': s.completedExposures,
        'failedExposures': s.failedExposures,
        'rejectedExposures': s.rejectedExposures,
        'totalIntegrationSecs': finiteOrNull(s.totalIntegrationSecs),
        'currentFilter': s.currentFilter,
        'isCapturing': s.isCapturing,
        'isAutofocusing': s.isAutofocusing,
        'avgHfr': finiteOrNull(s.avgHfr),
        'avgGuidingRmsRa': finiteOrNull(s.avgGuidingRmsRa),
        'avgGuidingRmsDec': finiteOrNull(s.avgGuidingRmsDec),
        'dbSessionId': s.dbSessionId,
      },
    };
  }

  @override
  void apply(RuntimeApplyContext context, Map<String, dynamic>? value) {
    if (value == null || context.networkBackend == null) return;

    final progress = value['progress'];
    if (progress is Map) {
      NodeStatus? status(Object? name) =>
          NodeStatus.values.where((s) => s.name == name).firstOrNull;
      final statuses = <String, NodeStatus>{};
      final rawStatuses = progress['nodeStatuses'];
      if (rawStatuses is Map) {
        rawStatuses.forEach((id, name) {
          final parsed = status(name);
          if (id is String && parsed != null) statuses[id] = parsed;
        });
      }
      final percent = progress['nodePercent'];
      final detail = progress['nodeDetail'];
      final structured = progress['nodeStructuredDetail'];
      final latest = progress['nodeLatestReport'];
      final phase = SequenceExecutionState.values
          .where((s) => s.name == progress['state'])
          .firstOrNull;
      if (phase == null) {
        throw const FormatException('Run progress names no known phase');
      }
      context
          .read(runRecordProvider.notifier)
          .mirrorHostProgress(
            SequenceProgress(
              state: phase,
              currentNodeId: jsonString(progress['currentNodeId']),
              currentNodeName: jsonString(progress['currentNodeName']),
              currentNodeStatus: status(progress['currentNodeStatus']),
              totalExposures: requireInt(progress, 'totalExposures'),
              completedExposures: requireInt(progress, 'completedExposures'),
              totalIntegrationSecs: requireDouble(
                progress,
                'totalIntegrationSecs',
              ),
              completedIntegrationSecs: requireDouble(
                progress,
                'completedIntegrationSecs',
              ),
              elapsedSecs: requireDouble(progress, 'elapsedSecs'),
              estimatedRemainingSecs: jsonDouble(
                progress['estimatedRemainingSecs'],
              ),
              currentTarget: jsonString(progress['currentTarget']),
              currentFilter: jsonString(progress['currentFilter']),
              currentFrameType: switch (jsonString(
                progress['currentFrameType'],
              )) {
                final name? => FrameType.fromImageType(name),
                null => null,
              },
              message: jsonString(progress['message']),
              messageIsFrameCount: progress['messageIsFrameCount'] == true,
              nodeStatuses: statuses,
              nodeProgressPercent: {
                if (percent is Map)
                  for (final e in percent.entries)
                    if (e.key is String && e.value is num)
                      e.key as String: (e.value as num).toDouble(),
              },
              nodeProgressDetail: {
                if (detail is Map)
                  for (final e in detail.entries)
                    if (e.key is String && e.value is String)
                      e.key as String: e.value as String,
              },
              nodeProgressStructuredDetail: _reportsFromJson(structured),
              nodeLatestReport: _reportsFromJson(latest),
            ),
          );
    }

    context
        .read(runRecordProvider.notifier)
        .setHeldByAction(value['heldByAction'] == true);
    final pauseReason = value['pauseReason'];
    context
        .read(runRecordProvider.notifier)
        .setPauseReason(pauseReason is String ? pauseReason : null);
    context
        .read(runRecordProvider.notifier)
        .setEndNote(jsonString(value['endNote']));

    final tally = value['tally'];
    if (tally is Map) {
      context.read(runRecordProvider.notifier).mirrorHostTally({
        for (final e in tally.entries)
          if (e.key is String &&
              e.value is List &&
              (e.value as List).length == 2)
            e.key as String: NodeExposureTally(
              captured: _countAt(e.value as List, 0),
              planned: _countAt(e.value as List, 1),
            ),
      });
    }

    final session = value['session'];
    if (session is Map) {
      context
          .read(sessionStateProvider.notifier)
          .mirrorHostSession(
            SessionState(
              isActive: session['isActive'] == true,
              startTime: jsonInstant(session['startTime'])?.toLocal(),
              targetName: jsonString(session['targetName']),
              targetRa: jsonDouble(session['targetRa']),
              targetDec: jsonDouble(session['targetDec']),
              totalExposures: requireInt(session, 'totalExposures'),
              completedExposures: requireInt(session, 'completedExposures'),
              failedExposures: requireInt(session, 'failedExposures'),
              rejectedExposures: requireInt(session, 'rejectedExposures'),
              totalIntegrationSecs: requireDouble(
                session,
                'totalIntegrationSecs',
              ),
              currentFilter: jsonString(session['currentFilter']),
              isCapturing: session['isCapturing'] == true,
              isAutofocusing: session['isAutofocusing'] == true,
              avgHfr: jsonDouble(session['avgHfr']),
              avgGuidingRmsRa: jsonDouble(session['avgGuidingRmsRa']),
              avgGuidingRmsDec: jsonDouble(session['avgGuidingRmsDec']),
              dbSessionId: jsonInt(session['dbSessionId']),
            ),
          );
    }
  }
}

int _countAt(List<dynamic> pair, int index) {
  final value = pair[index];
  if (value is num) return value.toInt();
  throw const FormatException('Tally count is not a number');
}

Map<String, Object?> _reportsJson(
  Map<String, InstructionProgressDetail> reports,
  Set<String> running,
) => {
  for (final e in reports.entries)
    if (running.contains(e.key))
      e.key: {
        'kind': e.value.wire.detailKind,
        'fields': e.value.wire.detailJson,
      },
};

Map<String, InstructionProgressDetail> _reportsFromJson(Object? reports) => {
  if (reports is Map)
    for (final e in reports.entries)
      if (e.key is String &&
          e.value is Map &&
          (e.value as Map)['kind'] is String)
        e.key as String: InstructionProgressDetail.fromStructuredData(
          detailKind: (e.value as Map)['kind'] as String,
          detailJson: (e.value as Map)['fields'],
        ),
};
