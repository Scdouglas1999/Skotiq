import 'package:skotiq_astro/skotiq_astro.dart' show observingNightOf;

import '../database/rows/accepted_lights.dart';
import '../database/rows/frame_type_record.dart';
import '../database/database.dart' as db;
import 'package:skotiq_astro/filters.dart';
import '../models/scheduler/integration_goal.dart';

const _unfiltered = 'Unfiltered';

/// Accepted light integration in one filter.
class FilterIntegration {
  const FilterIntegration({
    required this.filter,
    required this.frames,
    required this.seconds,
    this.noFilter = false,
  });

  /// The filter as captured, "Unfiltered" when the frame names none.
  final String filter;

  /// Whether these are the frames filed with no filter (blank), which a goal
  /// with no filter counts. A frame filed "Unfiltered" is a filter of that
  /// name, as the scheduler reads it.
  final bool noFilter;
  final int frames;
  final double seconds;

  /// The group these frames are counted in ([filterKey]).
  String get key => noFilter ? '' : filterKey(filter);
}

/// Accepted light frames grouped by filter, sorted by filter name.
///
/// Frames are grouped by the filter-name rule goals are matched by
/// ([filterKey]), and each group is named by its most common spelling (ties
/// alphabetical), so 'L', 'l' and 'Lum' are one row, as are 'Ha' and
/// 'Ha 7nm'. Frames filed blank are one "Unfiltered" row
/// ([FilterIntegration.noFilter]), before a filter named "Unfiltered".
List<FilterIntegration> acceptedLightsByFilter(
  Iterable<db.DbCapturedImage> frames,
) {
  final buckets = <String, _FilterBucket>{};
  for (final filed in acceptedLightsAsFiled(frames)) {
    final none = filed.filter.trim().isEmpty;
    final label = none ? _unfiltered : filed.filter;
    final bucket = buckets.putIfAbsent(
      none ? '' : filterKey(label),
      _FilterBucket.new,
    );
    bucket.frames += filed.frames;
    bucket.seconds += filed.seconds;
    bucket.labelCounts.update(
      label,
      (n) => n + filed.frames,
      ifAbsent: () => filed.frames,
    );
  }
  return [
    for (final MapEntry(:key, value: bucket) in buckets.entries)
      FilterIntegration(
        filter: bucket.label,
        frames: bucket.frames,
        seconds: bucket.seconds,
        noFilter: key.isEmpty,
      ),
  ]..sort((a, b) {
    final byName = a.filter.toLowerCase().compareTo(b.filter.toLowerCase());
    if (byName != 0) return byName;
    return a.noFilter == b.noFilter ? 0 : (a.noFilter ? -1 : 1);
  });
}

/// The accepted light integration a goal for [goalFilter] counts: the groups
/// that are the same filter by the filter-name rule ("Ha" counts the "Ha 7nm"
/// group, "R" never counts "UV/IR Cut"); the unfiltered goal (empty filter) counts the frames that name no
/// filter.
FilterIntegration acceptedInGoalFilter(
  List<FilterIntegration> accepted,
  String goalFilter,
) {
  final groups = _goalGroups(accepted, goalFilter);
  return FilterIntegration(
    filter: groups.length == 1 ? groups.single.filter : goalFilter,
    frames: groups.fold(0, (sum, f) => sum + f.frames),
    seconds: groups.fold(0.0, (sum, f) => sum + f.seconds),
  );
}

List<FilterIntegration> _goalGroups(
  List<FilterIntegration> accepted,
  String goalFilter,
) {
  if (goalFilter.trim().isEmpty) {
    return [
      for (final f in accepted)
        if (f.noFilter) f,
    ];
  }
  return [
    for (final f in accepted)
      if (!f.noFilter && sameFilter(f.filter, goalFilter)) f,
  ];
}

/// What each of [goals] counts as done, in the order given.
///
/// Two goals can name the same filter at different exposures. They share that
/// filter's accepted time, which fills them in order and leaves any surplus on
/// the last, so a filter's time is counted once however many goals name it.
List<FilterIntegration> acceptedPerGoal(
  List<FilterIntegration> accepted,
  List<IntegrationGoal> goals,
) {
  final left = <String, ({double seconds, int frames})>{};
  final lastInFilter = <String, int>{};
  for (var i = 0; i < goals.length; i++) {
    lastInFilter[_goalKey(accepted, goals[i].filter)] = i;
  }
  return [
    for (var i = 0; i < goals.length; i++)
      () {
        final goal = goals[i];
        final key = _goalKey(accepted, goal.filter);
        final available = left[key] ??= () {
          final all = acceptedInGoalFilter(accepted, goal.filter);
          return (seconds: all.seconds, frames: all.frames);
        }();
        final wanted = goal.frameCount * goal.exposureSeconds;
        final takesRest = lastInFilter[key] == i || available.seconds <= wanted;
        final seconds = takesRest ? available.seconds : wanted;
        final frames = takesRest
            ? available.frames
            : (available.frames * seconds / available.seconds).round();
        left[key] = (
          seconds: available.seconds - seconds,
          frames: available.frames - frames,
        );
        return FilterIntegration(
          filter: goal.filter,
          frames: frames,
          seconds: seconds,
        );
      }(),
  ];
}

/// Goals that count the same frames share them: keyed by the groups they
/// count, or by their own filter when they count none.
String _goalKey(List<FilterIntegration> accepted, String goalFilter) {
  final groups = _goalGroups(accepted, goalFilter);
  return groups.isEmpty
      ? 'none:${filterKey(goalFilter)}'
      : [for (final f in groups) f.key].join('|');
}

/// The group a filter name is counted in: its [filterIdentity], so every
/// spelling of one filter is one group; blank for no filter. A name the rule
/// reads no band from is its own group.
String filterKey(String filter) {
  if (filter.trim().isEmpty) return '';
  final identity = filterIdentity(filter);
  return identity.isEmpty ? 'name:${filter.trim().toLowerCase()}' : identity;
}

/// The sessions that imaged a target: every session holding one of its light
/// frames, and any session row that names the target.
///
/// A sequence run opens one session for all of its targets, so the session row
/// rarely names a target; the frames are what tie a night to a target.
Set<int> targetSessionIds(
  int targetId, {
  required Iterable<db.DbCapturedImage> frames,
  required Iterable<db.ImagingSession> sessions,
}) => {
  for (final frame in frames)
    if (frame.targetId == targetId && frame.isLight && frame.sessionId != null)
      frame.sessionId!,
  for (final session in sessions)
    if (session.targetId == targetId) session.id,
};

/// A target's integration goal, in seconds, and how much of it is done.
///
/// Progress is time: the goal is the target's per-filter integration goals
/// (frames x exposure), the ones Plan and the Scheduler write, and what is done
/// is the accepted light seconds in those filters, at whatever exposure they
/// were taken ([acceptedPerGoal]). Frame counts are shown beside it, never
/// instead of it. A target set up before those existed may carry only the old
/// single hours goal (`targets.goal_integration_secs`); with no per-filter
/// goal it still counts, as one goal over all filters, so a goal the user set
/// does not turn into "Not set".
class TargetGoal {
  const TargetGoal({
    required this.goalSecs,
    required this.doneSecs,
    required this.allFilters,
  });

  static const none = TargetGoal(goalSecs: 0, doneSecs: 0, allFilters: false);

  factory TargetGoal.of({
    required List<FilterIntegration> accepted,
    required List<IntegrationGoal> goals,
    required double oldTotalGoalSecs,
  }) {
    final perFilterGoalSecs = goals.fold(
      0.0,
      (sum, g) => sum + g.frameCount * g.exposureSeconds,
    );
    if (perFilterGoalSecs > 0) {
      return TargetGoal(
        goalSecs: perFilterGoalSecs,
        doneSecs: acceptedPerGoal(
          accepted,
          goals,
        ).fold(0.0, (sum, done) => sum + done.seconds),
        allFilters: false,
      );
    }
    if (oldTotalGoalSecs > 0) {
      return TargetGoal(
        goalSecs: oldTotalGoalSecs,
        doneSecs: accepted.fold(0.0, (sum, f) => sum + f.seconds),
        allFilters: true,
      );
    }
    return none;
  }

  /// Seconds the goal asks for; 0 when the target has none.
  final double goalSecs;

  /// Accepted seconds counted toward it.
  final double doneSecs;

  /// True when the goal is the old single total over every filter.
  final bool allFilters;

  bool get isSet => goalSecs > 0;

  double get completionFraction =>
      isSet ? (doneSecs / goalSecs).clamp(0.0, 1.0) : 0.0;

  double get remainingSecs =>
      isSet ? (goalSecs - doneSecs).clamp(0.0, double.infinity) : 0.0;

  bool get isComplete => isSet && doneSecs >= goalSecs;
}

/// How many observing nights (noon to noon, [observingNightOf]) [frames]
/// were taken on. The Darkroom groups a target's lights by the same night, so
/// a target's night count is the same wherever it is shown.
int observingNightCount(Iterable<db.DbCapturedImage> frames) =>
    {for (final frame in frames) observingNightOf(frame.capturedAt)}.length;

/// Multi-night progress of one target, from its frames and its goals.
class ProjectProgress {
  final db.DbTarget target;

  /// Sessions that imaged the target ([targetSessionIds]).
  final int sessionCount;

  /// Observing nights the target's light frames were taken on
  /// ([observingNightCount]).
  final int nightCount;

  /// Accepted light frames of the target.
  final int acceptedFrames;

  /// Exposure of the accepted light frames, seconds.
  final double integratedSecs;

  /// [integratedSecs] by filter.
  final List<FilterIntegration> filters;

  /// The target's goal ([TargetGoal]).
  final TargetGoal goal;

  /// When the newest of the target's light frames was taken.
  final DateTime? lastImagedAt;

  const ProjectProgress({
    required this.target,
    required this.sessionCount,
    required this.nightCount,
    required this.acceptedFrames,
    required this.integratedSecs,
    required this.filters,
    required this.goal,
    required this.lastImagedAt,
  });

  double get goalIntegrationSecs => goal.goalSecs;
  double get completionFraction => goal.completionFraction;
  double get remainingSecs => goal.remainingSecs;
  bool get isTracked => goal.isSet;
  bool get isCompleted => goal.isComplete;
  bool get hasAnyProgress => integratedSecs > 0.0 || acceptedFrames > 0;
}

/// Summarizes multi-night target progress from captured frames and goals.
///
/// The numbers are the ones the campaign rollup and the Darkroom show for the
/// same target: accepted light frames linked to the target, the sessions
/// those frames were taken in, and the target's integration goals.
class ProjectTrackingService {
  const ProjectTrackingService();

  List<ProjectProgress> summarize({
    required List<db.DbTarget> targets,
    required List<db.ImagingSession> sessions,
    required List<db.DbCapturedImage> frames,
    required List<IntegrationGoal> goals,
  }) {
    final framesByTarget = <int, List<db.DbCapturedImage>>{};
    for (final frame in frames) {
      final targetId = frame.targetId;
      if (targetId == null) continue;
      framesByTarget.putIfAbsent(targetId, () => []).add(frame);
    }
    final goalsByTarget = <int, List<IntegrationGoal>>{};
    for (final goal in goals) {
      goalsByTarget.putIfAbsent(goal.targetId, () => []).add(goal);
    }

    final progress = <ProjectProgress>[];
    for (final target in targets) {
      final targetFrames = framesByTarget[target.id] ?? const [];
      final filters = acceptedLightsByFilter(targetFrames);
      DateTime? lastImagedAt;
      for (final frame in targetFrames) {
        if (!frame.isLight) continue;
        if (lastImagedAt == null || frame.capturedAt.isAfter(lastImagedAt)) {
          lastImagedAt = frame.capturedAt;
        }
      }
      progress.add(
        ProjectProgress(
          target: target,
          sessionCount: targetSessionIds(
            target.id,
            frames: targetFrames,
            sessions: sessions,
          ).length,
          nightCount: observingNightCount(targetFrames.where((f) => f.isLight)),
          acceptedFrames: filters.fold(0, (sum, f) => sum + f.frames),
          integratedSecs: filters.fold(0.0, (sum, f) => sum + f.seconds),
          filters: filters,
          goal: TargetGoal.of(
            accepted: filters,
            goals: goalsByTarget[target.id] ?? const [],
            oldTotalGoalSecs: target.goalIntegrationSecs,
          ),
          lastImagedAt: lastImagedAt,
        ),
      );
    }

    progress.sort((a, b) {
      final aPriority = a.isTracked ? 0 : (a.hasAnyProgress ? 1 : 2);
      final bPriority = b.isTracked ? 0 : (b.hasAnyProgress ? 1 : 2);
      if (aPriority != bPriority) {
        return aPriority.compareTo(bPriority);
      }
      if (a.isTracked && b.isTracked) {
        final completionOrder = a.completionFraction.compareTo(
          b.completionFraction,
        );
        if (completionOrder != 0) {
          return completionOrder;
        }
      }
      final aLast = a.lastImagedAt?.millisecondsSinceEpoch ?? 0;
      final bLast = b.lastImagedAt?.millisecondsSinceEpoch ?? 0;
      if (aLast != bLast) {
        return bLast.compareTo(aLast);
      }
      return a.target.name.toLowerCase().compareTo(b.target.name.toLowerCase());
    });

    return progress;
  }
}

class _FilterBucket {
  int frames = 0;
  double seconds = 0.0;
  final Map<String, int> labelCounts = <String, int>{};

  String get label {
    String? best;
    var bestCount = -1;
    final keys = labelCounts.keys.toList()..sort();
    for (final key in keys) {
      final count = labelCounts[key]!;
      if (count > bestCount) {
        bestCount = count;
        best = key;
      }
    }
    return best ?? 'Unfiltered';
  }
}
