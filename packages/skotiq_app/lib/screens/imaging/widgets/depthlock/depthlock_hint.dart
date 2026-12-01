import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'depthlock_selection.dart';
import '../../../../services/depthlock_hint_dismissal.dart';

/// Whether the DepthLock hint should be on screen right now.
///
/// Three conditions, all of them about whether the operator could act on it:
/// a frame that could anchor a region is displayed, no goal exists yet, and
/// they have not dismissed it before, in this window or in the other one of
/// a link. A hint that appears next to a goal the
/// operator already made is noise, and one that appears over an unsolvable
/// frame is an invitation to a dead end.
final depthLockHintVisibleProvider = Provider<bool>((ref) {
  ref.watch(depthLockHintDismissalSyncProvider);
  final shared = ref.watch(
    noticeAcknowledgmentsProvider.select(
      (acks) => acks.tipDismissed(depthLockHintTipId),
    ),
  );
  if (shared) return false;
  final dismissed = ref.watch(depthLockHintDismissedProvider).valueOrNull;
  if (dismissed ?? true) return false;
  final goals = ref.watch(depthLockGoalsProvider).valueOrNull;
  if (goals == null || goals.isNotEmpty) return false;
  return ref.watch(depthLockSelectionProvider).canSelect;
});

/// The one-time introduction, as a dismissable strip above the canvas.
///
/// It takes no room at all once dismissed, and it is a banner rather than a
/// toast because it is an offer the operator may want to sit with for a
/// moment rather than a notice that has already happened.
class DepthLockHint extends ConsumerWidget {
  const DepthLockHint({super.key, this.onMarkRegion});

  /// Enters the region tool. Null renders the hint without its action, which
  /// is what a layout with no tool to enter should do.
  final VoidCallback? onMarkRegion;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(depthLockHintVisibleProvider)) {
      return const SizedBox.shrink();
    }
    Future<void> dismiss() => ref.read(depthLockHintDismisserProvider)();

    return Padding(
      padding: const EdgeInsets.only(bottom: SkotiqTokens.spaceSm),
      child: SkotiqBanner(
        title: 'Chasing something faint?',
        message: 'Mark it and Skotiq will keep track of how much deeper it '
            'still needs to go.',
        tone: BannerTone.info,
        icon: SkotiqIcons.target,
        action: onMarkRegion == null
            ? null
            : SkotiqButton(
                label: 'Mark a region',
                icon: SkotiqIcons.crosshair,
                size: ButtonSize.small,
                variant: ButtonVariant.secondary,
                onPressed: () {
                  // Taking the offer is also an answer: the hint has done its
                  // job and must not come back on the next frame.
                  dismiss();
                  onMarkRegion!();
                },
              ),
        onDismiss: dismiss,
      ),
    );
  }
}
