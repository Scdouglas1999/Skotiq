// The desktop's server and its Settings pages share one pairing database.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/host_pairing_store.dart';
import 'package:skotiq_desktop/host/host_pairing.dart';
import 'package:skotiq_remote_protocol/host.dart';

void main() {
  test('the server and the Settings pages read one pairing database, which '
      'outlives a server stop', () async {
    final database = PairingDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        hostPairingDatabaseProvider.overrideWithValue(database),
        ...hostPairingOverrides(),
      ],
    );
    addTearDown(container.dispose);

    final server = hostPairingService(container);
    final store = container.read(hostPairingStoreProvider);
    expect(store, isA<PairingDatabaseStore>());
    expect(
      identical((store! as PairingDatabaseStore).database, server.database),
      isTrue,
    );

    final code = await server.tokenManager.startPairing();
    await server.verifyPairing(
      code: code,
      deviceId: 'phone-1',
      deviceName: 'Phone',
      deviceType: 'mobile',
    );
    await server.close();

    expect(
      [for (final device in await store.activePairedDevices()) device.deviceId],
      ['phone-1'],
    );
  });
}
