import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/roles/sequencer_backend.dart';
import '../models/rig_activity.dart';
import '../models/sequence/sequence_models.dart';
import '../utils/logging_service.dart' show Log;
import 'flat_wizard_provider.dart';
import 'imaging_provider.dart' show imagingCaptureInFlightProvider;
import 'imaging_service_providers.dart' show rawCameraExposureInFlightProvider;
import 'meridian_flip_provider.dart' show isFlipInProgressProvider;
import 'runtime_mirror/channels/manual_loop_channel.dart'
    show manualLoopStatusProvider;
import 'sequence/sequence_progress.dart'
    show
        runHeldByActionProvider,
        sequenceExecutionStateProvider,
        sequenceLaunchInFlightProvider;
import 'session_provider.dart' show sessionStateProvider;

/// Reads one provider, as `Ref.read` does.
typedef RigRead = T Function<T>(ProviderListenable<T> provider);

/// The first activity other than [starting] that holds the camera or the
/// mount now, or null when the rig is free for it. With no [starting], the
/// first activity that holds it at all.
///
/// Each activity is read from its own live state, never from a claim it took:
/// an activity that died without cleaning up holds nothing once its own state
/// says it ended, so a restart or a resume is never blocked by it.
///
/// A paused run holds the rig for every start but a manual capture: Tonight
/// takes its frames (solve, center) while it holds the run paused.
///
/// A manual command is asked of the run alone ([manualCommandRefusal]).
RigActivity? rigHeldBy(RigRead read, {RigActivity? starting}) {
  if (starting != null && starting.isManualCommand) {
    return manualCommandRefusal(read, starting)?.activity;
  }
  for (final activity in RigActivity.values) {
    if (activity == starting) continue;
    final holds = switch (activity) {
      RigActivity.flats => read(flatWizardProvider.notifier).isBusy,
      RigActivity.flip => read(isFlipInProgressProvider),
      RigActivity.sequence => _runHolds(read, starting),
      RigActivity.manualCapture => read(manualCaptureHoldsProvider),
      RigActivity.focuserMove ||
      RigActivity.rotatorMove ||
      RigActivity.filterChange ||
      RigActivity.slew => false,
    };
    if (holds) return activity;
  }
  return null;
}

/// A manual capture holds the camera: a capture of the imaging service, a Loop
/// between its frames, or a headless camera exposure.
final manualCaptureHoldsProvider = Provider<bool>(
  (ref) =>
      ref.watch(imagingCaptureInFlightProvider) ||
      ref.watch(sessionStateProvider.select((s) => s.isCapturing)) ||
      ref.watch(rawCameraExposureInFlightProvider),
);

/// What uses the camera on this host now, or null when none of the
/// activities named in [CameraUse] does. A paused run is not using it.
///
/// [askFlats] false skips the flat wizard, for a caller that knows it was
/// never opened: reading it builds it, and building it reads the database.
CameraUse? cameraUseNow(RigRead read, {bool askFlats = true}) {
  final run = read(sequenceExecutionStateProvider);
  if (read(sequenceLaunchInFlightProvider) ||
      (run.ownsHardware && run != SequenceExecutionState.paused)) {
    return CameraUse.sequence;
  }
  if (read(manualLoopStatusProvider).looping) return CameraUse.loop;
  if (read(rawCameraExposureInFlightProvider)) return CameraUse.apiExposure;
  if (read(manualCaptureHoldsProvider)) return CameraUse.capture;
  if (askFlats && read(flatWizardProvider.notifier).isBusy) {
    return CameraUse.flats;
  }
  return null;
}

bool _runHolds(RigRead read, RigActivity? starting) {
  if (read(sequenceLaunchInFlightProvider)) return true;
  final run = read(sequenceExecutionStateProvider);
  if (starting == RigActivity.manualCapture &&
      run == SequenceExecutionState.paused) {
    return false;
  }
  return run.ownsHardware;
}

/// Why the run refuses the manual [command] now, or null when it admits it.
///
/// A run that drives the rig (running, recovering, stopping, a stop that
/// failed, or a start still under way) refuses it; a paused run admits it,
/// as it admits a manual autofocus or centering. The sentences are the run's
/// own refusals of those.
RigHeld? manualCommandRefusal(RigRead read, RigActivity command) {
  final byHand = command.byHand;
  if (byHand == null) {
    throw ArgumentError.value(command, 'command', 'not a manual command');
  }
  final String? reason = read(sequenceLaunchInFlightProvider)
      ? 'A sequence is starting. Wait for it to start, then pause it to '
            '$byHand by hand.'
      : switch (read(sequenceExecutionStateProvider)) {
          SequenceExecutionState.running =>
            'A sequence is running. Pause it to $byHand by hand.',
          SequenceExecutionState.recovering =>
            'The sequence is recovering from a problem. Wait for it to '
                'finish to $byHand by hand.',
          SequenceExecutionState.stopping =>
            'The sequence is stopping. Wait for it to end to $byHand by hand.',
          SequenceExecutionState.stopFailed =>
            'The sequence did not stop. Stop it again before you $byHand '
                'by hand.',
          SequenceExecutionState.idle ||
          SequenceExecutionState.paused ||
          SequenceExecutionState.completed ||
          SequenceExecutionState.failed ||
          SequenceExecutionState.cleanupFailed ||
          SequenceExecutionState.finalizing => null,
        };
  if (reason == null) return null;
  return RigHeld(RigActivity.sequence, command: command, reason: reason);
}

/// [manualCommandRefusal], followed: a control shows it as its disabled
/// reason.
final manualCommandRefusalProvider = Provider.family<RigHeld?, RigActivity>(
  (ref, command) => manualCommandRefusal(ref.watch, command),
);

/// Sends the manual [command] when the run admits it; throws its [RigHeld]
/// refusal otherwise.
///
/// [holdsRunOn] is the run's own sequencer, given where the run is (not on a
/// linked client, whose host admits the command again). There a paused run
/// is held for the command, so nothing resumes it underneath, and released
/// paused after it. A run another manual action holds keeps that hold.
Future<T> sendManualCommand<T>(
  RigRead read,
  RigActivity command,
  Future<T> Function() send, {
  SequencerBackend? holdsRunOn,
}) async {
  final refused = manualCommandRefusal(read, command);
  if (refused != null) throw refused;
  final holder = 'manual ${command.operation}';
  final held =
      holdsRunOn != null && await _holdPausedRun(read, holdsRunOn, holder);
  try {
    return await send();
  } finally {
    if (held) await _releaseHold(holdsRunOn, holder);
  }
}

Future<bool> _holdPausedRun(
  RigRead read,
  SequencerBackend run,
  String holder,
) async {
  if (read(sequenceExecutionStateProvider) != SequenceExecutionState.paused ||
      read(runHeldByActionProvider)) {
    return false;
  }
  try {
    await run.sequencerHoldForAction(holder: holder);
    return true;
  } catch (error) {
    Log.warning(
      'A $holder could not hold the paused run',
      source: 'RigActivity',
      error: error,
    );
    await _releaseHold(run, holder);
    return false;
  }
}

Future<void> _releaseHold(SequencerBackend run, String holder) async {
  try {
    await run.sequencerReleaseActionHold(holder: holder);
  } catch (error) {
    Log.warning(
      'A $holder could not release its hold on the run',
      source: 'RigActivity',
      error: error,
    );
  }
}

/// A start or a manual [command] refused because [activity] holds the rig.
class RigHeld extends StateError {
  RigHeld(this.activity, {this.command, String? reason})
    : super(reason ?? 'Cannot start: ${activity.busy}.');

  final RigActivity activity;

  /// The manual command refused; null for a refused start.
  final RigActivity? command;
}
