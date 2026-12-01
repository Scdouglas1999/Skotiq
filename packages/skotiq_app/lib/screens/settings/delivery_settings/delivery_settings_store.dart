part of '../delivery_settings.dart';

/// The v58 `content_json` classes in the order the UI offers them, with the
/// wording an operator reads.
const Map<ArtifactContent, String> kArtifactContentLabels =
    <ArtifactContent, String>{
  ArtifactContent.linearMasters: 'Linear masters',
  ArtifactContent.draftRender: 'Draft render',
  ArtifactContent.stageExports: 'Stage exports',
  ArtifactContent.nightReport: 'Night report',
};

/// The sentence a destination's status line states.
extension DeliveryDestinationStatus on DeliveryDestinationView {
  DeliveryStatusLine get status => DeliveryStatusLine.of(this);
}

/// Ticks once per completed retry-sweep pass, so a surface reading the journal
/// can find out that the journal moved.
///
/// Deliberately NOT `autoDispose`. The page below invalidates itself on each
/// tick, and an auto-disposing stream would drop to zero listeners in the gap
/// between that invalidation and the rebuild that re-listens — which on a
/// broadcast stream means the pass that arrives in that gap is heard by nobody.
/// One subscription for the life of the container is the cheaper mistake.
final deliverySweepPassesProvider = StreamProvider<DeliveryRunReport>((ref) {
  return ref.watch(deliveryRetrySweeperProvider).passes;
});

/// Every configured destination with its last run and keyring state, plus the
/// rows that would not decode.
///
/// Invalidated by every mutation on this page, which is what re-reads the
/// journal — the status line is a report, never a prediction.
///
/// Also re-read whenever the retry sweep completes a pass: the sweep writes the
/// same journal on its own timer, and the settings shell keeps the section
/// mounted, so nothing else would re-read it.
///
/// The tick invalidates rather than being watched, so a sweep re-reads the page
/// exactly the way a mutation on it does: `AsyncValue.when` skips its loading
/// branch for a refresh but not for a reload, so `ref.watch` here would blank
/// the whole section back to "Reading delivery destinations..." every time the
/// overnight timer ran a pass.
final deliveryDestinationsProvider =
    FutureProvider.autoDispose<DeliveryDestinations>((ref) {
  ref.listen<AsyncValue<DeliveryRunReport>>(
    deliverySweepPassesProvider,
    (_, __) => ref.invalidateSelf(),
  );
  return ref.watch(deliverySettingsStoreProvider).listDestinations();
});

/// Runs one delivery retry pass and answers what it did, or null when a pass
/// was already in flight and this one was folded into it.
typedef DeliverySweepRequest = Future<DeliveryRunReport?> Function();

/// Runs the retry sweep the operator's "Retry now" asks for.
///
/// A seam over [deliveryRetrySweeperProvider] so a widget test can drive the
/// action without the real transports reaching for a filesystem or an SSH
/// host. Production reads the same sweeper the overnight timer arms, which is
/// what keeps one pass at a time over one journal.
final deliverySweepRequestProvider = Provider<DeliverySweepRequest>(
  (ref) => ref.watch(deliveryRetrySweeperProvider).sweepOnce,
);

/// Reads the devices currently paired with this install.
typedef PairedDesktopReader = Future<List<PairedDeviceRecord>> Function();

/// Seam over the pairing store so a peer row's pairing state can be driven
/// in a test without opening the on-disk pairing store. An app that serves no
/// clients has no devices paired with it.
final pairedDesktopReaderProvider = Provider<PairedDesktopReader>((ref) {
  final store = ref.watch(hostPairingStoreProvider);
  return store == null ? () async => const [] : store.activePairedDevices;
});

/// The paired devices a peer destination could be answered by.
///
/// Watched only by the peer rows, so an install with no peer destination never
/// opens the pairing database from this page.
final deliveryPairedDesktopsProvider =
    FutureProvider.autoDispose<List<PairedDeviceRecord>>((ref) {
  return ref.watch(pairedDesktopReaderProvider)();
});
