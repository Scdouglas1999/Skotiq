import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../utils/snackbar_helper.dart';

/// "Continue" on a History row whose run can be picked up from its
/// checkpoint. Restoring loads the plan and its progress; nothing moves until
/// the operator presses Start.
class ContinueRunButton extends ConsumerWidget {
  const ContinueRunButton({super.key, required this.runId});

  /// The History row's `sequence_runs.id`.
  final int runId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final run = ref.watch(continuableRunProvider).valueOrNull;
    if (run == null ||
        run.runId != runId ||
        !ref.watch(sequenceExecutionStateProvider).canStart) {
      return const SizedBox.shrink();
    }
    final info = run.checkpoint;
    final frames = info.completedExposures;
    return Tooltip(
      message: 'Loads this run again at frame $frames. Nothing moves until '
          'you press Start.',
      child: SkotiqButton(
        label: 'Continue run',
        icon: LucideIcons.playCircle,
        variant: ButtonVariant.secondary,
        size: ButtonSize.small,
        onPressed: () => _restore(context, ref, info),
      ),
    );
  }

  Future<void> _restore(
    BuildContext context,
    WidgetRef ref,
    CheckpointInfo info,
  ) async {
    try {
      await ref.read(sequenceExecutorProvider).restoreFromCheckpoint();
      if (!context.mounted) return;
      final frames = info.completedExposures;
      context.showSuccessSnackBar(
        'Restored ${info.sequenceName} at $frames '
        '${frames == 1 ? 'frame' : 'frames'}. Nothing moves until you press '
        'Start.',
      );
    } catch (e) {
      if (!context.mounted) return;
      context.showErrorSnackBar(
          'Could not restore the run: ${userFacingError(e)}');
    }
  }
}
