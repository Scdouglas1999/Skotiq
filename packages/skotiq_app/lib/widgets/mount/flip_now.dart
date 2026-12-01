// Flip now, from every screen that offers it: one question, then the night
// action controller's flip, which during a running run asks the run's own
// meridian trigger to flip at its next safe point and otherwise flips the
// mount at once.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../localization/skotiq_localizations.dart';
import '../../services/night_actions/manual_action_gating.dart';
import '../../services/night_actions/night_action_api.dart';
import '../../services/night_actions/night_action_controller.dart';
import '../../services/night_actions/night_text.dart';
import '../../utils/confirm_dialog.dart';

/// Asks once, then flips. Null when the operator declined; otherwise how
/// the flip ended.
Future<FlipNowOutcome?> confirmAndFlipNow(
  BuildContext context,
  WidgetRef ref,
) async {
  final l10n = context.l10n;
  final runRequest = ref.read(sequenceExecutionStateProvider) ==
      SequenceExecutionState.running;
  final go = await ConfirmDialog.show(
    context: context,
    title: l10n.text('mountFlipConfirmTitle'),
    message: l10n.text(
      runRequest ? 'mountFlipConfirmRun' : 'mountFlipConfirmNow',
    ),
    confirmLabel: l10n.text('mountFlipConfirmGo'),
    cancelLabel: l10n.text('cancel'),
  );
  if (!go) return null;
  final refused = manualActionDisabledReason(
    ref.read(nightActionInputsProvider),
    ManualActionId.flip,
  );
  if (refused != null) {
    return FlipNowOutcome(runRequest: runRequest, error: refused);
  }
  await ref.read(nightActionApiProvider).flipNow();
  final ManualActionState after = ref.read(nightActionStateProvider);
  return FlipNowOutcome(runRequest: runRequest, error: after.error);
}

/// How a confirmed Flip now ended.
class FlipNowOutcome {
  const FlipNowOutcome({required this.runRequest, this.error});

  /// The flip was asked of the running run rather than made now.
  final bool runRequest;

  /// Why the flip did not go, or null when it did.
  final NightText? error;
}
