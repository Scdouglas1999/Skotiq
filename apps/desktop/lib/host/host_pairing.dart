import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_app/services/host_pairing_store.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../headless_api/auth/pairing_service.dart';

/// The one connection this process holds to its pairing database: the
/// server's pairing routes and the Settings pages share it. The server opens
/// and closes on every Remote Access toggle; this stays open.
final hostPairingDatabaseProvider = Provider<PairingDatabase>((ref) {
  final database = PairingDatabase();
  ref.onDispose(database.close);
  return database;
});

/// The server's pairing service over [hostPairingDatabaseProvider]. Stopping
/// the server leaves the database open for the Settings pages.
PairingService hostPairingService(ProviderContainer container) =>
    PairingService(
      database: container.read(hostPairingDatabaseProvider),
      closesDatabase: false,
    );

/// The desktop app's pairing store, over [hostPairingDatabaseProvider].
List<Override> hostPairingOverrides() => [
  hostPairingStoreProvider.overrideWith(
    (ref) => PairingDatabaseStore(
      ref.watch(hostPairingDatabaseProvider),
      deliveryChannel: _configuredDeliveryChannel,
    ),
  ),
];

/// The push delivery the host's configuration names. A host whose
/// configuration cannot be read reports none.
Future<PushDeliveryChannel> _configuredDeliveryChannel() async {
  try {
    final dir = await resolveSkotiqDataDirectory();
    final config = await PushConfig.load(appSupportDir: dir.path);
    return config.hasCloudChannel || config.mock
        ? PushDeliveryChannel.cloud
        : PushDeliveryChannel.none;
  } on MissingPluginException {
    return PushDeliveryChannel.none;
  } catch (e) {
    // An unreadable push_config.json shows as an unconfigured host; the log
    // is the only place the difference survives.
    Log.warning(
      'Could not read the host push configuration; reporting no cloud channel: '
      '$e',
      source: 'PushDeliveryTargets',
    );
    return PushDeliveryChannel.none;
  }
}
