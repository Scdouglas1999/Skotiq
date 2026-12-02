import '../../../services/frame_quality_assessment_service.dart'
    show FrameGradeDecision, FrameGradeEvent, FrameGradeRunSummary;
import '../../sequence/run_event_state.dart' show runGradingProvider;
import '../runtime_mirror_channel.dart';
import '../runtime_mirror_codec.dart';

/// The run grader's counts and newest reject on the host.
///
/// A client hears them from the run's frame events, so one that connected
/// or reconnected mid-run showed no counts and no last reject until the
/// next frame was graded.
class RunGradingChannel extends RuntimeMirrorChannel<FrameGradeRunSummary> {
  const RunGradingChannel();

  @override
  String get key => 'runGrading';

  @override
  get source => runGradingProvider;

  @override
  Map<String, dynamic>? encode(FrameGradeRunSummary value) {
    final reject = value.lastReject;
    return {
      'accepted': value.accepted,
      'rejected': value.rejected,
      'consecutiveRejects': value.consecutiveRejects,
      'lastReject': reject == null
          ? null
          : {
              'frame': reject.frame,
              'total': reject.total,
              'reason': reject.reason,
              'path': reject.path,
              'hfr': finiteOrNull(reject.hfr),
              'eccentricity': finiteOrNull(reject.eccentricity),
              'starCount': reject.starCount,
              'at': reject.timestamp.toUtc().millisecondsSinceEpoch,
            },
    };
  }

  @override
  void apply(RuntimeApplyContext context, Map<String, dynamic>? value) {
    if (value == null) return;
    final accepted = jsonInt(value['accepted']);
    final rejected = jsonInt(value['rejected']);
    final consecutive = jsonInt(value['consecutiveRejects']);
    // A summary missing a count is not the host's; keep what is shown.
    if (accepted == null || rejected == null || consecutive == null) return;
    final reject = value['lastReject'];
    final at = reject is Map ? jsonInstant(reject['at']) : null;
    final frame = reject is Map ? jsonInt(reject['frame']) : null;
    final total = reject is Map ? jsonInt(reject['total']) : null;
    final reason = reject is Map ? jsonString(reject['reason']) : null;
    context
        .read(runGradingProvider.notifier)
        .applyHost(
          FrameGradeRunSummary(
            accepted: accepted,
            rejected: rejected,
            consecutiveRejects: consecutive,
            lastReject:
                reject is Map &&
                    at != null &&
                    frame != null &&
                    total != null &&
                    reason != null
                ? FrameGradeEvent(
                    frame: frame,
                    total: total,
                    decision: FrameGradeDecision.rejected,
                    reason: reason,
                    path: jsonString(reject['path']),
                    hfr: jsonDouble(reject['hfr']),
                    eccentricity: jsonDouble(reject['eccentricity']),
                    starCount: jsonInt(reject['starCount']),
                    acceptedTotal: accepted,
                    rejectedTotal: rejected,
                    consecutiveRejects: consecutive,
                    timestamp: at.toLocal(),
                  )
                : null,
          ),
        );
  }
}
