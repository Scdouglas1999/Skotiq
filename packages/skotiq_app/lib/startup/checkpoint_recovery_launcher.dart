import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../utils/snackbar_helper.dart';
import '../utils/startup_surface_queue.dart';
import 'app_ui_context.dart';
import 'host_startup_question.dart';

/// Offers the run the app was interrupted under ("Recover sequence?") at
/// launch, in the [StartupSurface.checkpointRecovery] turn, and then puts
/// back the plan that was open in the editor.
class CheckpointRecoveryLauncher extends ConsumerStatefulWidget {
  const CheckpointRecoveryLauncher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CheckpointRecoveryLauncher> createState() =>
      _CheckpointRecoveryLauncherState();
}

class _CheckpointRecoveryLauncherState
    extends ConsumerState<CheckpointRecoveryLauncher> {
  Future<AppStartupCheckpointOutcome>? _checkpointCheck;
  bool _checkpointCheckRunning = false;
  late final StartupSurfaceQueue _startupQueue;
  late final HostStartupQuestion _checkpointQuestion;

  @override
  void initState() {
    super.initState();
    _startupQueue = ref.read(startupSurfaceQueueProvider);
    _checkpointQuestion = HostStartupQuestion(
      ref: ref,
      queue: _startupQueue,
      surfaces: const [StartupSurface.checkpointRecovery],
      mounted: () => mounted,
    )..expectTurns();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkCheckpointIfNeeded());
    });
  }

  @override
  void dispose() {
    _checkpointQuestion.passTurns();
    super.dispose();
  }

  /// A companion that has not reached its host has no checkpoint to offer;
  /// the check waits for the link ([HostStartupQuestion]).
  Future<AppStartupCheckpointOutcome> _checkCheckpointIfNeeded({
    bool linked = false,
  }) {
    if (!linked && !_checkpointQuestion.readyToAsk()) {
      return Future.value(AppStartupCheckpointOutcome.deferred);
    }
    if (_checkpointCheck case final running?) return running;
    _checkpointCheckRunning = true;
    return _checkpointCheck = _performCheckpointCheck().whenComplete(() {
      _checkpointCheckRunning = false;
      _startupQueue.pass(StartupSurface.checkpointRecovery);
    }).then((outcome) async {
      // After the checkpoint prompt: a run it restored has loaded its own
      // plan, and the open plan only fills an empty editor.
      await _restoreOpenPlan();
      return outcome;
    });
  }

  /// Put back the plan that was open in the editor when Skotiq last stopped,
  /// and say so when it carries edits that were never saved.
  Future<void> _restoreOpenPlan() async {
    if (!mounted) return;
    // The container outlives this launcher; the restore can finish after it.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final restored = await restoreOpenPlan(container.read);
      if (restored == null || !restored.unsaved || !mounted) return;
      final ui = appUiContext(ref.read, context);
      if (ui == null || !ui.mounted) return;
      ui.showInfoSnackBar(
        'Restored "${restored.sequence.name}", the plan you were editing '
        'when Skotiq last closed. It is not saved yet.',
      );
    } catch (e) {
      container.read(loggingServiceProvider).warning(
            'Could not restore the open plan: $e',
            source: 'CheckpointRecovery',
          );
    }
  }

  Future<AppStartupCheckpointOutcome> _performCheckpointCheck() async {
    try {
      final backend = ref.read(sequencerBackendProvider);
      final hostControl = ref.read(linkedHostControlProvider);
      final hostLink = ref.read(linkedHostLinkProvider);

      // The host's start-up set where its checkpoints are before this
      // window showed.
      if (await hostRunHoldsCheckpoint(hostControl)) {
        return AppStartupCheckpointOutcome.noRecovery;
      }
      if (hostOpenPlanDefersCheckpoint(
        linkedClient: hostControl != null,
        hostHasOpenPlan: ref.read(currentSequenceProvider) != null,
      )) {
        return AppStartupCheckpointOutcome.deferred;
      }

      final run = await readContinuableRun(backend);
      if (run == null || !run.offersRecoveryAtLaunch(now: DateTime.now())) {
        return AppStartupCheckpointOutcome.noRecovery;
      }
      final info = run.checkpoint;

      if (!mounted) return AppStartupCheckpointOutcome.failed;

      return _startupQueue.turn(
        StartupSurface.checkpointRecovery,
        () => _answeringCheckpointPrompt(() => runAppCheckpointRecovery(
              choose: (lastFailure) async {
                if (!mounted) return null;
                // A linked client asks again when the prompt's turn comes:
                // the host may have started a run while other startup
                // prompts were up, and its checkpoint is then that run's.
                if (await hostRunHoldsCheckpoint(hostControl)) {
                  return AppCheckpointRecoveryChoice.later;
                }
                if (!mounted) return null;
                if (ref.read(restoredCheckpointProvider) != null) {
                  return AppCheckpointRecoveryChoice.later;
                }
                final ui = appUiContext(ref.read, context);
                if (ui == null || !ui.mounted) {
                  ref.read(loggingServiceProvider).warning(
                        'No window to ask about the interrupted run on; the '
                        'checkpoint is left as it is',
                        source: 'CheckpointRecovery',
                      );
                  return null;
                }
                final remoteHost = hostLink?.serverHost;
                BuildContext? dialogContext;
                void closePrompt() {
                  final open = dialogContext;
                  if (open != null && open.mounted) {
                    Navigator.of(open).pop(AppCheckpointRecoveryChoice.later);
                  }
                }

                // The prompt describes the checkpoint at the moment it
                // opened. Once a run starts or another prompt restores it
                // (on a linked client: on the host) the checkpoint is that
                // run's, so the prompt closes itself and leaves it alone:
                // Discard would delete the run's resume point.
                final hostRun = ref.listenManual<SequenceExecutionState>(
                  sequenceExecutionStateProvider,
                  (_, next) {
                    if (!next.canStart) closePrompt();
                  },
                );
                final restored = ref.listenManual<CheckpointInfo?>(
                  restoredCheckpointProvider,
                  (_, next) {
                    if (next != null) closePrompt();
                  },
                );
                // The checkpoint is the host's: a client that leaves the
                // host closes its prompt, and the next link asks again.
                final hostChange = ref.listenManual<SkotiqBackend>(
                  backendProvider,
                  (previous, next) {
                    if (ref.read(isRemoteClientProvider) &&
                        !identical(previous, next)) {
                      closePrompt();
                    }
                  },
                );
                try {
                  return await showDialog<AppCheckpointRecoveryChoice>(
                    context: ui,
                    barrierDismissible: false,
                    builder: (routeContext) {
                      dialogContext = routeContext;
                      return buildCheckpointRecoveryDialog(
                        context: routeContext,
                        info: info,
                        failure: lastFailure,
                        remoteHost: remoteHost,
                      );
                    },
                  );
                } finally {
                  hostRun.close();
                  restored.close();
                  hostChange.close();
                }
              },
              canRecover: () async =>
                  (await backend.sequencerGetStatus()).isIdle &&
                  ref.read(sequenceExecutionStateProvider).canStart,
              checkpointStillResumable: () async =>
                  await readContinuableRun(backend) != null,
              // Restore only: the run is loaded with its progress and waits
              // for the operator's Start. Nothing executes from this dialog.
              resume: () =>
                  ref.read(sequenceExecutorProvider).restoreFromCheckpoint(),
              discard: backend.discardCheckpoint,
            )),
      );
    } catch (e) {
      ref.read(loggingServiceProvider).error('Error checking checkpoint: $e',
          source: 'CheckpointRecovery', fields: {'error': e.toString()});
      return AppStartupCheckpointOutcome.failed;
    }
  }

  /// Runs the checkpoint prompt and tells the start-up queue when the
  /// operator settled the interrupted run in it, so Quick Start does not ask
  /// about the same run again.
  Future<AppStartupCheckpointOutcome> _answeringCheckpointPrompt(
    Future<AppStartupCheckpointOutcome> Function() prompt,
  ) async {
    final outcome = await prompt();
    if (outcome == AppStartupCheckpointOutcome.resumed ||
        outcome == AppStartupCheckpointOutcome.discarded) {
      _startupQueue.answered(StartupSurface.checkpointRecovery);
    }
    return outcome;
  }

  @override
  Widget build(BuildContext context) {
    // A companion that deferred recovery starts it once the host link exists,
    // and asks again each time it links after leaving its host. Back on the
    // same link after a drop, the host may have restarted inside the grace
    // and left a run it can continue, so a finished check asks again.
    _checkpointQuestion.listen(
      asked: () => _checkpointCheck != null,
      ask: () => unawaited(_checkCheckpointIfNeeded(linked: true)),
      forgetOnLeavingHost: () => _checkpointCheck = null,
      forgetOnReturn: () {
        if (_checkpointCheckRunning) return false;
        _checkpointCheck = null;
        return true;
      },
    );
    return widget.child;
  }
}

enum AppStartupCheckpointOutcome {
  noRecovery,
  resumed,
  discarded,

  /// A remote client left the host's checkpoint untouched.
  deferred,
  failed,
}

enum AppCheckpointRecoveryChoice {
  resume,
  discard,

  /// Leave the checkpoint where it is. Offered up front only to a remote
  /// client, because the checkpoint belongs to the host: linking in must not
  /// force a choice between restarting the host's run and deleting its
  /// recovery state.
  later,
}

/// What a failed recovery attempt actually left behind.
///
/// [checkpointStillResumable] is read from the backend after the failure, so
/// the dialog states what is true now.
@visibleForTesting
class CheckpointAttemptFailure {
  final Object error;
  final bool checkpointStillResumable;

  const CheckpointAttemptFailure({
    required this.error,
    required this.checkpointStillResumable,
  });
}

/// Whether the linked host ([hostControl], null where the imaging host is
/// this process) has a run in flight. Its checkpoint is then that live run's,
/// so a client joining it is shown the run and is never offered to recover
/// it.
@visibleForTesting
Future<bool> hostRunHoldsCheckpoint(HostControlSession? hostControl) async =>
    hostControl != null && await hostControl.hostRunInFlight();

/// A linked client leaves a host checkpoint alone when the host already has
/// a plan open in the editor. An idle host with an empty editor still offers
/// recovery. This does not resume or discard.
@visibleForTesting
bool hostOpenPlanDefersCheckpoint({
  required bool linkedClient,
  required bool hostHasOpenPlan,
}) =>
    linkedClient && hostHasOpenPlan;

/// The startup "Recover Sequence?" modal.
///
/// The modal cannot be dismissed by tapping outside it: an interrupted run is
/// decided, not swiped away. "Not now" appears only after an attempt failed
/// (a read-only checkpoint directory, a corrupt file); it leaves the
/// checkpoint on disk and lets the operator into the app to fix the cause.
///
/// Restore loads the interrupted run's sequence and progress and leaves it
/// ready; nothing moves until the operator presses Start.
///
/// [remoteHost] is set when this app is a linked client of a remote rig. The
/// checkpoint is then the host's: the modal names the host and always offers
/// "Leave it".
@visibleForTesting
Widget buildCheckpointRecoveryDialog({
  required BuildContext context,
  required CheckpointInfo info,
  required CheckpointAttemptFailure? failure,
  String? remoteHost,
}) {
  final isRemote = remoteHost != null;
  final canRetry = failure == null || failure.checkpointStillResumable;
  final aftermath = canRetry
      ? 'The checkpoint is still on disk. Retry, or discard it to start fresh.'
      : 'This checkpoint can no longer be restored. Discard it to clear the '
          'prompt.';
  final colors = SkotiqColors.of(context);
  final ageMinutes = ContinuableRun(info).ageSeconds(now: DateTime.now()) ~/ 60;
  final ageStr = ageMinutes < 60
      ? '${ageMinutes}m ago'
      : '${ageMinutes ~/ 60}h ${ageMinutes % 60}m ago';
  final integration = DurationFormat.of(
    Duration(seconds: info.completedIntegrationSecs.round()),
    style: DurationStyle.short,
  );
  final frames = info.completedExposures;

  return AlertDialog(
    backgroundColor: colors.surface,
    shape: RoundedRectangleBorder(
      borderRadius: SkotiqTokens.borderRadiusInline8,
      side: BorderSide(color: colors.border),
    ),
    title: Row(
      children: [
        Icon(
          SkotiqIcons.warning,
          size: 22,
          color: colors.warning,
        ),
        const SizedBox(width: 12),
        Text(
          'Recover sequence?',
          style: TextStyle(color: colors.textPrimary),
        ),
      ],
    ),
    // The backend's failure text has any length, so the content scrolls.
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isRemote
                ? 'A sequence on $remoteHost was interrupted. Restore loads '
                    'its sequence and progress on the rig. Nothing moves until '
                    'you press Start. Leave it to decide later.'
                : 'A previous sequence was interrupted. Restore loads its '
                    'sequence and progress. Nothing moves until you press '
                    'Start.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: SkotiqTypography.fontSize13,
            ),
          ),
          const SizedBox(height: 16),
          SkotiqCard(
            variant: CardVariant.standard,
            borderRadius: SkotiqTokens.radiusInline8,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _checkpointInfoRow(colors, 'Sequence', info.sequenceName),
                const SizedBox(height: 6),
                _checkpointInfoRow(colors, 'Saved', ageStr),
                const SizedBox(height: 6),
                _checkpointInfoRow(
                  colors,
                  'Completed',
                  '$frames ${frames == 1 ? 'frame' : 'frames'} '
                      '($integration integration)',
                ),
              ],
            ),
          ),
          if (failure != null) ...[
            const SizedBox(height: 16),
            SkotiqBanner(
              title: 'Recovery did not complete',
              message: '${userFacingError(failure.error)}\n\n'
                  '$aftermath',
              tone: BannerTone.error,
            ),
          ],
        ],
      ),
    ),
    actions: [
      if (isRemote)
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(
            AppCheckpointRecoveryChoice.later,
          ),
          label: 'Leave it',
          variant: ButtonVariant.ghost,
        )
      else if (failure != null)
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(),
          label: 'Not now',
          variant: ButtonVariant.ghost,
        ),
      SkotiqButton(
        onPressed: () => Navigator.of(context).pop(
          AppCheckpointRecoveryChoice.discard,
        ),
        label: 'Discard',
        variant: ButtonVariant.destructive,
      ),
      if (canRetry)
        SkotiqButton(
          onPressed: () => Navigator.of(context).pop(
            AppCheckpointRecoveryChoice.resume,
          ),
          label: failure == null ? 'Restore' : 'Retry restore',
        ),
    ],
  );
}

Widget _checkpointInfoRow(SkotiqColors colors, String label, String value) {
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 80,
        child: Text(
          label,
          style: SkotiqTypography.labelSm.copyWith(color: colors.textMuted),
        ),
      ),
      Expanded(
        child: Text(
          value,
          style: SkotiqTypography.h6.copyWith(color: colors.textPrimary),
        ),
      ),
    ],
  );
}

@visibleForTesting
Future<AppStartupCheckpointOutcome> runAppCheckpointRecovery({
  required Future<AppCheckpointRecoveryChoice?> Function(
    CheckpointAttemptFailure? lastFailure,
  ) choose,
  required Future<void> Function() resume,
  required Future<void> Function() discard,
  required Future<bool> Function() checkpointStillResumable,
  Future<bool> Function()? canRecover,
}) async {
  CheckpointAttemptFailure? lastFailure;
  while (true) {
    final choice = await choose(lastFailure);
    if (choice == null) return AppStartupCheckpointOutcome.failed;

    try {
      if (choice != AppCheckpointRecoveryChoice.later &&
          canRecover != null &&
          !await canRecover()) {
        return AppStartupCheckpointOutcome.deferred;
      }
      switch (choice) {
        case AppCheckpointRecoveryChoice.resume:
          await resume();
          return AppStartupCheckpointOutcome.resumed;
        case AppCheckpointRecoveryChoice.discard:
          await discard();
          return AppStartupCheckpointOutcome.discarded;
        case AppCheckpointRecoveryChoice.later:
          return AppStartupCheckpointOutcome.deferred;
      }
    } catch (error) {
      // A probe that fails itself reads as "cannot be resumed".
      var stillResumable = false;
      try {
        stillResumable = await checkpointStillResumable();
      } catch (probeError) {
        Log.warning(
          'Could not tell whether the checkpoint survived the failed '
          'attempt: $probeError',
          source: 'CheckpointRecovery',
        );
      }
      lastFailure = CheckpointAttemptFailure(
        error: error,
        checkpointStillResumable: stillResumable,
      );
    }
  }
}
