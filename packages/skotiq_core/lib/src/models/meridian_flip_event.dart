import 'package:equatable/equatable.dart';
import 'package:skotiq_bridge/events.dart'
    show
        FlipReport,
        FlipReport_Aborted,
        FlipReport_Completed,
        FlipReport_Failed,
        FlipReport_Progress,
        FlipReport_RetryScheduled,
        FlipReport_StepCompleted,
        FlipReport_StepFailed,
        FlipReport_StepStarted,
        FlipReport_Starting;

import 'flip_step.g.dart';

export 'flip_step.g.dart';

/// The step a native `FlipStep` name (`EnablingTracking`) names.
FlipStep? flipStepFromNativeName(String stepName) =>
    FlipStep.values.where((step) => step.wire == stepName).firstOrNull;

extension FlipStepExtension on FlipStep {
  String get description {
    switch (this) {
      case FlipStep.enablingTracking:
        return 'Turning mount tracking on before slewing';
      case FlipStep.confirmingTracking:
        return 'Checking that the mount follows the sky';
      case FlipStep.pausingGuider:
        return 'Pausing autoguiding before the flip';
      case FlipStep.slewingToTarget:
        return 'Slewing mount to target on opposite pier side';
      case FlipStep.verifyingPierSide:
        return 'Verifying mount has changed pier side';
      case FlipStep.plateSolvingAndCentering:
        return 'Plate solving and centering target';
      case FlipStep.refocusing:
        return 'Running autofocus after flip';
      case FlipStep.resumingGuider:
        return 'Restarting autoguiding';
      case FlipStep.settling:
        return 'Waiting for mount to settle';
    }
  }
}

/// One step of a running meridian flip, as the native flip executor reports
/// it (the bridge's `FlipReport`, a step named as `FlipStep` spells it).
sealed class MeridianFlipEvent extends Equatable {
  const MeridianFlipEvent();

  /// The event a flip progress report carries.
  static MeridianFlipEvent fromReport(FlipReport report) => switch (report) {
    FlipReport_Starting(:final targetName) => MeridianFlipStarting(
      targetName: targetName,
    ),
    FlipReport_StepStarted(:final step, :final stepIndex, :final totalSteps) =>
      MeridianFlipStepStarted(
        step: flipStepFromNativeName(step),
        stepIndex: stepIndex,
        totalSteps: totalSteps,
      ),
    FlipReport_StepCompleted(:final step) => MeridianFlipStepCompleted(
      step: flipStepFromNativeName(step),
    ),
    FlipReport_StepFailed(:final step, :final error) => MeridianFlipStepFailed(
      step: flipStepFromNativeName(step),
      error: error,
    ),
    FlipReport_Progress(:final percent) => MeridianFlipProgress(
      percent: percent,
    ),
    FlipReport_RetryScheduled(
      :final attempt,
      :final maxAttempts,
      :final delaySecs,
    ) =>
      MeridianFlipRetryScheduled(
        attempt: attempt,
        maxAttempts: maxAttempts,
        delaySecs: delaySecs,
      ),
    FlipReport_Completed(:final durationSecs) => MeridianFlipCompleted(
      durationSecs: durationSecs,
    ),
    FlipReport_Failed(:final error, :final actionTaken) => MeridianFlipFailed(
      error: error,
      actionTaken: actionTaken,
    ),
    FlipReport_Aborted(:final reason) => MeridianFlipAborted(reason: reason),
  };
}

class MeridianFlipStarting extends MeridianFlipEvent {
  const MeridianFlipStarting({this.targetName});
  final String? targetName;
  @override
  List<Object?> get props => [targetName];
}

/// A step has started. [step] is null for a step this build has no name for.
class MeridianFlipStepStarted extends MeridianFlipEvent {
  const MeridianFlipStepStarted({this.step, this.stepIndex, this.totalSteps});
  final FlipStep? step;
  final int? stepIndex;
  final int? totalSteps;
  @override
  List<Object?> get props => [step, stepIndex, totalSteps];
}

class MeridianFlipStepCompleted extends MeridianFlipEvent {
  const MeridianFlipStepCompleted({this.step});
  final FlipStep? step;
  @override
  List<Object?> get props => [step];
}

class MeridianFlipStepFailed extends MeridianFlipEvent {
  const MeridianFlipStepFailed({this.step, this.error});
  final FlipStep? step;
  final String? error;
  @override
  List<Object?> get props => [step, error];
}

/// How far the whole flip is, 0 to 100.
class MeridianFlipProgress extends MeridianFlipEvent {
  const MeridianFlipProgress({this.percent});
  final int? percent;
  @override
  List<Object?> get props => [percent];
}

/// An attempt failed and the next is scheduled. [attempt] is the one that
/// failed, counted from 1.
class MeridianFlipRetryScheduled extends MeridianFlipEvent {
  const MeridianFlipRetryScheduled({
    this.attempt,
    this.maxAttempts,
    this.delaySecs,
  });
  final int? attempt;
  final int? maxAttempts;
  final double? delaySecs;
  @override
  List<Object?> get props => [attempt, maxAttempts, delaySecs];
}

class MeridianFlipCompleted extends MeridianFlipEvent {
  const MeridianFlipCompleted({this.durationSecs});
  final double? durationSecs;
  @override
  List<Object?> get props => [durationSecs];
}

/// The flip failed after all retries.
class MeridianFlipFailed extends MeridianFlipEvent {
  const MeridianFlipFailed({this.error, this.actionTaken});
  final String? error;
  final String? actionTaken;
  @override
  List<Object?> get props => [error, actionTaken];
}

class MeridianFlipAborted extends MeridianFlipEvent {
  const MeridianFlipAborted({this.reason});
  final String? reason;
  @override
  List<Object?> get props => [reason];
}
