import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart'
    show DeviceConnectionState, SequenceExecutionState;
import 'package:skotiq_core/providers.dart'
    show
        appVersionProvider,
        cameraStateProvider,
        mountStateProvider,
        sequenceExecutionStateProvider,
        sequencerBackendProvider;
import 'package:skotiq_updater/skotiq_updater.dart';
import 'package:skotiq_core/utils.dart';

// The updater package knows nothing about the rig. This file is where the app
// gives it the three things it needs from the host: the running version, the
// data directory, and the rules for when an update may be offered or applied.

typedef UpdateApplySafetyReader = T Function<T>(ProviderListenable<T> provider);

/// The process's update state machine: one, whether updates are driven from a
/// window, the REST API or a LAN push.
///
/// Reads the running app's version from [appVersionProvider], and lets that
/// provider's error bubble when it has not been overridden at startup: the
/// update server decides whether to advertise a newer build from this string,
/// so a substituted default breaks update polling with nothing on screen to
/// say so.
final updateControllerProvider = Provider<UpdateController>((ref) {
  final versionInfo = ref.watch(appVersionProvider);
  final controller = UpdateController.forApp(
    currentVersion: versionInfo.version,
    currentBuildNumber: versionInfo.buildNumber,
    dataDirectory: resolveSkotiqDataDirectory,
    applySafetyCheck: () => defaultUpdateApplySafetyCheckWithReader(ref.read),
  );
  ref.onDispose(controller.dispose);
  return controller;
});

/// What the windows show of [updateControllerProvider].
final updateProvider = StateNotifierProvider<UpdateNotifier, UpdateState>((
  ref,
) {
  final versionInfo = ref.watch(appVersionProvider);
  return UpdateNotifier(
    currentVersion: versionInfo.version,
    currentBuildNumber: versionInfo.buildNumber,
    dataDirectory: resolveSkotiqDataDirectory,
    controller: ref.watch(updateControllerProvider),
  );
});

/// One thing the rig is doing that an update waits for.
class UpdateHold {
  const UpdateHold({
    required this.promptReason,
    required this.applyRefusal,
    this.holdsPrompt = true,
    this.isRun = false,
    this.checkpointsRun = false,
  });

  /// Completes "the update prompt is held back because ...".
  final String promptReason;

  /// Why an apply is refused.
  final String applyRefusal;

  /// False for what only an apply waits for: swapping the running binary
  /// needs a parked mount and a warm camera, while telling someone a release
  /// exists only must not talk over an observing run.
  final bool holdsPrompt;

  /// The hold is the run itself.
  final bool isRun;

  /// The run is under way, so an apply saves its checkpoint before refusing.
  /// A run that is ending or failed to end is not checkpointed: its
  /// finalization decides whether a checkpoint stays.
  final bool checkpointsRun;
}

/// Everything the rig is doing now that an update waits for, in the order an
/// operator is told.
List<UpdateHold> updateHolds(UpdateApplySafetyReader read) {
  final sequenceState = read(sequenceExecutionStateProvider);
  final camera = read(cameraStateProvider);
  final cameraConnected =
      camera.connectionState == DeviceConnectionState.connected;
  final mount = read(mountStateProvider);
  final mountConnected =
      mount.connectionState == DeviceConnectionState.connected;
  return [
    if (_runHold(sequenceState) case final hold?) hold,
    if (cameraConnected && camera.isExposing)
      const UpdateHold(
        promptReason: 'the camera is exposing',
        applyRefusal: 'Cannot apply an update while the camera is exposing.',
      ),
    if (cameraConnected && camera.coolerActive)
      const UpdateHold(
        promptReason: 'the camera cooler is active',
        applyRefusal: 'Cannot apply an update while the camera cooler is '
            'active. Warm the camera and wait for cooler power to reach 0% '
            'first.',
        holdsPrompt: false,
      ),
    if (mountConnected && mount.isSlewing)
      const UpdateHold(
        promptReason: 'the mount is slewing',
        applyRefusal: 'Cannot apply an update while the mount is slewing.',
      ),
    if (mountConnected && !mount.isParked)
      const UpdateHold(
        promptReason: 'the mount is not parked',
        applyRefusal: 'Cannot apply an update until the mount is parked.',
        holdsPrompt: false,
      ),
  ];
}

/// What a run in [state] holds an update for, or null once the run has
/// settled: a failed stop may leave the hardware imaging, and finalization is
/// still writing the run's records.
UpdateHold? _runHold(SequenceExecutionState state) {
  UpdateHold underWay(String state) => UpdateHold(
        promptReason: 'a sequence is $state',
        applyRefusal: 'Cannot apply an update while a sequence is $state. '
            'Stop the sequence before applying the update.',
        isRun: true,
        checkpointsRun: true,
      );
  return switch (state) {
    SequenceExecutionState.idle ||
    SequenceExecutionState.completed ||
    SequenceExecutionState.failed =>
      null,
    SequenceExecutionState.running => underWay('running'),
    SequenceExecutionState.paused => underWay('paused'),
    SequenceExecutionState.recovering => underWay('recovering'),
    SequenceExecutionState.stopping => underWay('stopping'),
    SequenceExecutionState.finalizing => const UpdateHold(
        promptReason: 'a sequence is finishing',
        applyRefusal: 'Cannot apply an update while a sequence is finishing. '
            'Apply it once the sequence has ended.',
        isRun: true,
      ),
    SequenceExecutionState.stopFailed => const UpdateHold(
        promptReason: 'a sequence stop failed',
        applyRefusal: 'Cannot apply an update: the sequence stop failed and '
            'the camera or mount may still be working. Stop the sequence '
            'again before applying the update.',
        isRun: true,
      ),
    SequenceExecutionState.cleanupFailed => const UpdateHold(
        promptReason: "a sequence's cleanup failed",
        applyRefusal: "Cannot apply an update: the sequence's cleanup "
            'failed. Stop the sequence again to finish it before applying '
            'the update.',
        isRun: true,
      ),
  };
}

/// Whether the run itself holds an update now.
bool updateRunHolds(UpdateApplySafetyReader read) =>
    _runHold(read(sequenceExecutionStateProvider)) != null;

Future<void> _checkpointIfSessionLoaded(UpdateApplySafetyReader read) async {
  final sequenceState = read(sequenceExecutionStateProvider);
  if (sequenceState == SequenceExecutionState.idle) {
    return;
  }

  await read(sequencerBackendProvider).saveCheckpoint();
}

/// Run the update-apply safety gate against any Riverpod reader.
///
/// Accepting the reader rather than only a widget/provider [Ref] lets the
/// headless OTA controller use the exact same checks through its root
/// [ProviderContainer]. This keeps GUI and remotely-triggered updates from
/// drifting into different hardware-safety behavior.
Future<void> defaultUpdateApplySafetyCheckWithReader(
  UpdateApplySafetyReader read,
) async {
  final hold = updateHolds(read).firstOrNull;
  if (hold != null) {
    if (hold.checkpointsRun) {
      try {
        await read(sequencerBackendProvider).saveCheckpoint();
      } catch (e, stackTrace) {
        Log.error(
          'Failed to save checkpoint before refusing update apply: $e',
          source: 'UpdateNotifier',
          error: e,
          stackTrace: stackTrace,
        );
      }
    }
    throw UpdateException(hold.applyRefusal);
  }

  try {
    await _checkpointIfSessionLoaded(read);
  } catch (e) {
    throw UpdateException(
      'Cannot apply update because the current session checkpoint '
      'could not be saved: $e',
    );
  }
}

/// Live view of [updatePromptHeldBackReason]: an update found during a run is
/// offered when the rig goes idle, not at the next scheduled check up to
/// twelve hours later.
final updatePromptHoldProvider = Provider<String?>((ref) {
  // Watched, not read, so this recomputes as the rig's state changes; only
  // what the hold depends on, so telemetry polls do not recompute it.
  ref.watch(sequenceExecutionStateProvider);
  ref.watch(
    cameraStateProvider.select((c) => (c.connectionState, c.isExposing)),
  );
  ref.watch(mountStateProvider.select((m) => (m.connectionState, m.isSlewing)));
  return updatePromptHeldBackReason(ref.read);
});

/// Why an update prompt is being held back right now, or null when it may be
/// shown.
///
/// The apply gate's holds without those only an apply waits for
/// ([UpdateHold.holdsPrompt]).
///
/// Suppressing the prompt never suppresses the check: the update is found and
/// held in state, so it is waiting in Settings the moment the operator looks.
String? updatePromptHeldBackReason(UpdateApplySafetyReader read) {
  for (final hold in updateHolds(read)) {
    if (hold.holdsPrompt) return hold.promptReason;
  }
  return null;
}
