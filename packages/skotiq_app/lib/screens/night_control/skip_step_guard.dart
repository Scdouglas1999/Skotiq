import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../localization/skotiq_localizations.dart';
import '../../utils/confirm_dialog.dart';
import 'data/plan/plan_steps_provider.dart';

/// Asks before a Skip that ends the night: the step under way is the plan's
/// last imaging, so the run goes straight to its closing steps (a park moves
/// the mount) or ends. Every Skip control goes through this one gate.
///
/// Returns true when the skip may go ahead: it leaves imaging to do, or the
/// operator confirmed.
Future<bool> confirmSkipStep(BuildContext context, WidgetRef ref) async {
  final closing = ref.read(nightSkipEndsRunProvider);
  if (closing == null) return true;
  final l10n = context.l10n;
  return ConfirmDialog.show(
    context: context,
    title: l10n.text('skipEndsNightTitle'),
    message: closing.isEmpty
        ? l10n.text('skipEndsNightNothingAfter')
        : l10n.text(
            'skipEndsNightClosingAfter',
            params: {'steps': closing.join(', ')},
          ),
    confirmLabel: l10n.text('skipEndsNightConfirm'),
    cancelLabel: l10n.text('cancel'),
    isDestructive: true,
  );
}
