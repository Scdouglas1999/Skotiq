import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/localization/skotiq_localizations.dart';
import 'package:skotiq_app/services/night_actions/night_action_api.dart'
    show ManualActionId;
import 'package:skotiq_app/services/night_actions/night_action_controller.dart'
    show nightActionStateProvider;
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
    this.planFrames = 0,
    this.currentTarget,
    this.framesCompleted = 0,
    this.framesTotal = 0,
    this.elapsedSeconds = 0,
    this.remainingSeconds,
    this.filter = '',
    this.nodeName = '',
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
    planName: plan?.name,
    planFrames: plan?.totalExposures ?? 0,
    currentTarget: _nonBlank(progress.currentTarget),
    framesCompleted: progress.completedExposures,
    framesTotal: progress.totalExposures,
    elapsedSeconds: progress.elapsedSecs.round(),
    remainingSeconds: progress.estimatedRemainingSecs?.round(),
    filter: progress.currentFilter?.trim() ?? '',
    nodeName: progress.currentNodeName?.trim() ?? '',
    step: runningStepKind(progress),
    pausedFor: pausedFor,
  );

  final SequenceExecutionState exec;

  /// The plan the phone holds; null when it holds none.
  final String? planId;
  final String? planName;

  /// The frames the plan takes, for a run whose progress has no total yet.
  final int planFrames;

  /// The target the run reports, null until it reports one.
  final String? currentTarget;
  final int framesCompleted;
  final int framesTotal;
  final int elapsedSeconds;
  final int? remainingSeconds;

  /// The filter in use, empty when none is.
  final String filter;

  /// The running step's name, empty when none runs.
  final String nodeName;

  /// What the running step does, while the run is running.
  final RunningStepKind step;

  /// What holds a paused run, null when nothing is named.
  final String? pausedFor;

  /// The target the run images, else the plan's name.
  String get target => currentTarget ?? planName ?? '';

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

  String get _stepText => switch (step) {
    RunningStepKind.exposing =>
      filter.isEmpty ? 'Exposing' : 'Exposing $filter',
    RunningStepKind.centering => 'Centering',
    RunningStepKind.focusing => 'Autofocus',
    RunningStepKind.guiding => 'Guiding',
    RunningStepKind.other => nodeName.isEmpty ? 'Running' : nodeName,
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
