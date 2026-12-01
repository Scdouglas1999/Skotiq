import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';

/// Whether the DepthLock introduction has already been shown and dismissed.
final depthLockHintDismissedProvider = StreamProvider<bool>((ref) {
  return ref
      .watch(settingsDaoProvider)
      .watch(StoreSettings.depthLockHintDismissed);
});

/// Records the dismissal: in this app's settings, so it survives a restart,
/// and in the shared acknowledgments, so the other end of a link hides the
/// tip too.
final depthLockHintDismisserProvider = Provider<Future<void> Function()>((ref) {
  final dao = ref.watch(settingsDaoProvider);
  return () {
    _shareDismissal(ref);
    return dao.write(StoreSettings.depthLockHintDismissed, true);
  };
});

void _shareDismissal(Ref ref) {
  final acks = ref.read(noticeAcknowledgmentsProvider.notifier);
  acks.state = acks.state.dismissingTip(depthLockHintTipId);
}

/// Keeps the two records of the dismissal together. A dismissal stored in
/// this app's settings is shared with the other end of a link, and one that
/// arrives from there is stored here, so a restart on either end does not
/// bring the tip back.
final depthLockHintDismissalSyncProvider = Provider<void>((ref) {
  final dao = ref.watch(settingsDaoProvider);
  // Scheduled: a provider must not change another one while it is built.
  void reconcile() => Future.microtask(() {
        final stored = ref.read(depthLockHintDismissedProvider).valueOrNull;
        final shared = ref
            .read(noticeAcknowledgmentsProvider)
            .tipDismissed(depthLockHintTipId);
        if (stored == true && !shared) _shareDismissal(ref);
        if (shared && stored == false) {
          dao.write(StoreSettings.depthLockHintDismissed, true);
        }
      });
  ref.listen<AsyncValue<bool>>(
    depthLockHintDismissedProvider,
    (_, __) => reconcile(),
    fireImmediately: true,
  );
  ref.listen<bool>(
    noticeAcknowledgmentsProvider.select(
      (acks) => acks.tipDismissed(depthLockHintTipId),
    ),
    (_, __) => reconcile(),
    fireImmediately: true,
  );
});
