import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/services/night_actions/night_action_api.dart'
    show ManualActionId;
import 'package:skotiq_app/services/night_actions/night_action_controller.dart'
    show nightActionStateProvider;
import 'package:skotiq_app/services/night_session/night_session_frames.dart'
    show nightRunLightRowsProvider;
import 'package:skotiq_app/services/run_control/run_control.dart'
    show runHeldForKey;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import 'run_job_state.dart';

/// The run as the phone's background surfaces show it: the ongoing
/// notification, the imaging session, the Live Activity, the watch
/// complication and the voice assistants each map this one value to their
/// channel.
class PhoneRunSnapshot {
  const PhoneRunSnapshot({
    required this.exec,
    this.planId,
    this.planName,
    this.planFrames,
    this.currentTarget,
    this.framesCompleted = 0,
    this.framesTotal = 0,
    this.elapsedSeconds = 0,
    this.remainingSeconds,
    this.filter,
    this.nodeName,
    this.step = RunningStepKind.other,
    this.pausedFor,
  });

  /// [progress] as the run reports it, [plan] the plan the phone holds and
  /// [pausedFor] what holds a paused run (`ongoingPausedForProvider`).
  factory PhoneRunSnapshot.of(
    SequenceExecutionState exec,
    SequenceProgress progress, {
    Sequence? plan,
    String? pausedFor,
  }) => PhoneRunSnapshot(
    exec: exec,
    planId: plan?.id,
    planName: _nonBlank(plan?.name),
    planFrames: plan?.totalExposures,
    currentTarget: _nonBlank(progress.currentTarget),
    framesCompleted: progress.completedExposures,
    framesTotal: progress.totalExposures,
    elapsedSeconds: progress.elapsedSecs.round(),
    remainingSeconds: progress.estimatedRemainingSecs?.round(),
    filter: _nonBlank(progress.currentFilter),
    nodeName: _nonBlank(progress.currentNodeName),
    step: runningStepKind(progress, plan: plan),
    pausedFor: pausedFor,
  );

  final SequenceExecutionState exec;

  /// The plan the phone holds; null when it holds none.
  final String? planId;
  final String? planName;

  /// The frames the plan takes, for a run whose progress has no total yet;
  /// null without a plan.
  final int? planFrames;

  /// The target the run reports, null until it reports one.
  final String? currentTarget;
  final int framesCompleted;
  final int framesTotal;
  final int elapsedSeconds;
  final int? remainingSeconds;

  /// The filter in use, null when none is.
  final String? filter;

  /// The running step's name, null when none runs.
  final String? nodeName;

  /// What the running step does, while the run is running.
  final RunningStepKind step;

  /// What holds a paused run, null when nothing is named.
  final String? pausedFor;

  /// The target the run images, else the plan's name.
  String? get target => currentTarget ?? planName;

  /// [value] as the native surfaces (the Live Activity's ContentState, the
  /// watch payload, the voice status JSON) spell it: none is an empty string.
  static String nativeText(String? value) => value ?? '';

  /// The run's state in the words the Live Activity and the watch
  /// complication read (`ContentState.jobState` on the Swift side). A running
  /// run reads as what its step does.
  String get jobState => switch (exec) {
    SequenceExecutionState.idle => 'idle',
    SequenceExecutionState.running => switch (step) {
      RunningStepKind.centering => 'centering',
      RunningStepKind.focusing => 'focusing',
      RunningStepKind.guiding => 'guiding',
      RunningStepKind.exposing || RunningStepKind.other => 'exposing',
    },
    SequenceExecutionState.paused => 'paused',
    SequenceExecutionState.recovering => 'recovering',
    SequenceExecutionState.completed => 'completed',
    SequenceExecutionState.failed => 'failed',
    SequenceExecutionState.stopping ||
    SequenceExecutionState.stopFailed ||
    SequenceExecutionState.cleanupFailed ||
    SequenceExecutionState.finalizing => 'stopping',
  };

  /// The run's state in the words the voice assistants read
  /// (`executionState` in the voice status JSON). A stop, a finalization or
  /// its cleanup that has not settled reads as stopping.
  String get stateWord => switch (exec) {
    SequenceExecutionState.idle => 'idle',
    SequenceExecutionState.running => 'running',
    SequenceExecutionState.paused => 'paused',
    SequenceExecutionState.recovering => 'recovering',
    SequenceExecutionState.completed => 'completed',
    SequenceExecutionState.failed => 'failed',
    SequenceExecutionState.stopping ||
    SequenceExecutionState.stopFailed ||
    SequenceExecutionState.cleanupFailed ||
    SequenceExecutionState.finalizing => 'stopping',
  };

  /// The ongoing notification's line: what the run is doing now, then its
  /// frame count, out of the plan's total when the plan has one.
  String get ongoingText {
    final now = switch (exec) {
      SequenceExecutionState.running => _stepText,
      SequenceExecutionState.paused => pausedFor ?? 'Paused',
      SequenceExecutionState.recovering => 'Recovering',
      SequenceExecutionState.stopping ||
      SequenceExecutionState.finalizing ||
      SequenceExecutionState.stopFailed ||
      SequenceExecutionState.cleanupFailed => 'Stopping',
      SequenceExecutionState.completed => 'Finished',
      SequenceExecutionState.failed => 'Failed',
      SequenceExecutionState.idle => 'Starting',
    };
    final total = framesTotal;
    final done = framesCompleted;
    if (total <= 0) return done > 0 ? '$now · $done exposures' : now;
    final percent = done > 0 ? ' (${(done / total * 100).round()}%)' : '';
    return '$now · $done/$total exposures$percent';
  }

  /// What the voice assistants say about the run, word for word: Siri reads
  /// it from the App Group cache, Assistant from the status shortcut's label.
  String get spokenSummary {
    final on = target ?? 'the current target';
    final frames = '$framesCompleted of $framesTotal frames';
    return switch (exec) {
      SequenceExecutionState.idle => 'No sequence is active.',
      SequenceExecutionState.completed =>
        'Sequence finished. $frames captured on $on.',
      SequenceExecutionState.failed => 'Sequence failed on target $on.',
      SequenceExecutionState.paused =>
        'Sequence is paused on target $on. $frames complete.',
      SequenceExecutionState.recovering =>
        'Sequence is recovering on target $on.',
      SequenceExecutionState.stopping ||
      SequenceExecutionState.stopFailed ||
      SequenceExecutionState.cleanupFailed ||
      SequenceExecutionState.finalizing =>
        'Sequence is stopping. $frames complete on $on.',
      SequenceExecutionState.running =>
        'Sequence is running on $on. $frames complete.'
            '${_spokenEta(remainingSeconds)}',
    };
  }

  static String _spokenEta(int? secs) {
    if (secs == null || secs <= 0) return '';
    if (secs < 60) return ' Less than a minute remaining.';
    final mins = (secs / 60).round();
    if (mins < 60) return ' About $mins minutes remaining.';
    final hours = mins ~/ 60;
    final remMins = mins % 60;
    final hourWord = hours == 1 ? 'hour' : 'hours';
    if (remMins == 0) return ' About $hours $hourWord remaining.';
    return ' About $hours $hourWord $remMins minutes remaining.';
  }

  String get _stepText => switch (step) {
    RunningStepKind.exposing =>
      filter == null ? 'Exposing' : 'Exposing $filter',
    RunningStepKind.centering => 'Centering',
    RunningStepKind.focusing => 'Autofocus',
    RunningStepKind.guiding => 'Guiding',
    RunningStepKind.other => nodeName ?? 'Running',
  };

  List<Object?> get _fields => [
    exec,
    planId,
    planName,
    planFrames,
    currentTarget,
    framesCompleted,
    framesTotal,
    elapsedSeconds,
    remainingSeconds,
    filter,
    nodeName,
    step,
    pausedFor,
  ];

  @override
  bool operator ==(Object other) {
    if (other is! PhoneRunSnapshot) return false;
    final a = _fields;
    final b = other._fields;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(_fields);

  @override
  String toString() => 'PhoneRunSnapshot(${_fields.join(', ')})';
}

String? _nonBlank(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// The run as the phone shows it now.
final phoneRunSnapshotProvider = Provider<PhoneRunSnapshot>(
  (ref) => PhoneRunSnapshot.of(
    ref.watch(sequenceExecutionStateProvider),
    ref.watch(sequenceProgressProvider),
    plan: ref.watch(currentSequenceProvider),
    pausedFor: ref.watch(ongoingPausedForProvider),
  ),
);

/// What a paused run is paused for, for the ongoing notification: the manual
/// action that holds it, else why it paused in the host's words, as the run
/// band shows it. Null while the run is not paused.
final ongoingPausedForProvider = Provider<String?>((ref) {
  if (ref.watch(sequenceExecutionStateProvider) !=
      SequenceExecutionState.paused) {
    return null;
  }
  return ongoingHoldText(
        held: ref.watch(runHeldByActionProvider),
        action: ref.watch(nightActionStateProvider.select((s) => s.active)),
      ) ??
      ref.watch(runPauseReasonProvider);
});

/// What holds a run a manual action paused, in the notification's English:
/// the action this phone runs, else a manual action from another window.
/// Null when no action holds it.
String? ongoingHoldText({
  required bool held,
  required ManualActionId? action,
}) => held ? _english.text(runHeldForKey(action)) : null;

final _english = SkotiqLocalizations(const Locale('en'));

/// The HFR of the run's latest measured light frame, as its grader recorded
/// it; null before the run has one. Read by the Live Activity only: on a
/// linked phone it keeps the host's frame rows in view.
final phoneRunHfrProvider = Provider<double?>((ref) {
  final lights = ref.watch(nightRunLightRowsProvider);
  for (final row in lights.reversed) {
    if (row.hfr case final hfr?) return hfr;
  }
  return null;
});
