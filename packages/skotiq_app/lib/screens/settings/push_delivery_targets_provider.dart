/// Truthful "can a critical alert actually reach a phone?" state for the
/// notification settings surface.
///
/// On Android a stock build's FCM client is a dormant scaffold pending
/// Firebase provisioning (`apps/mobile/android/app/google-services.json` is
/// absent), so the phone logs
/// `FCM not configured (no google-services.json); push registration dormant`
/// and never registers a token. A plain ON switch would assert a capability
/// the system does not have.
///
/// Two authorities answer the question, depending on where this code runs:
///   * a remote controller (phone/tablet paired to a host) asks the host over
///     `GET /api/push/targets` — its own local pairing DB knows nothing about
///     who has registered with the host;
///   * the host itself asks its pairing store ([hostPairingStoreProvider]).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../../services/host_pairing_store.dart';

/// Whether a critical alert could actually be delivered to a phone right now.
///
/// Never throws: a host that cannot be reached is reported as "cannot
/// deliver", which is the honest answer — an alert really would not arrive.
final pushDeliveryTargetsProvider = FutureProvider<PushDeliveryTargets>((
  ref,
) {
  final backend = ref.watch(backendProvider);
  if (backend.hostPlace.offersLink) {
    return PushDeliveryTargets.none;
  }
  return ref.watch(_pushDeliveryTargetsReadProvider)(ref);
});

/// The phones the imaging host can reach: the linked host's own count, or the
/// tokens paired with this machine.
final _pushDeliveryTargetsReadProvider =
    hostRoleProvider<Future<PushDeliveryTargets> Function(Ref ref)>(
  here: (_) => _pairedHere,
  linked: (_, host) => (_) => _pairedWithHost(host.notifications),
);

Future<PushDeliveryTargets> _pairedWithHost(HostNotifications host) async {
  try {
    return await host.getPushDeliveryTargets();
  } catch (e) {
    // An unreachable/older host cannot be shown as "delivery works".
    // Logged because "host unreachable" and "host has no push targets"
    // render identically in settings, and only the first is actionable.
    Log.warning(
      'Could not query push delivery targets from the host; reporting no '
      'delivery targets: $e',
      source: 'PushDeliveryTargets',
    );
    return PushDeliveryTargets.none;
  }
}

Future<PushDeliveryTargets> _pairedHere(Ref ref) async {
  final store = ref.watch(hostPairingStoreProvider);
  if (store == null) return PushDeliveryTargets.none;
  try {
    return await store.pushDeliveryTargets();
  } catch (e) {
    // Same reasoning as the host's count: a failed pairing-database read must
    // not be presented as "no phones registered", which is what the settings
    // row would otherwise say about a rig that does have devices paired.
    Log.warning(
      'Could not read locally registered push tokens; reporting no delivery '
      'targets: $e',
      source: 'PushDeliveryTargets',
    );
    return PushDeliveryTargets.none;
  }
}
