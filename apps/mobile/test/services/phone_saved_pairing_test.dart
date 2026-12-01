// The saved pairing a typed address may reuse: only a direct row at exactly
// that host, port and scheme, and only one holding both a token and the
// fingerprint it was paired with.

import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_mobile/services/phone_rig_connection.dart';
import 'package:skotiq_mobile/services/saved_servers_service.dart';
import 'package:skotiq_remote_protocol/client.dart';

void main() {
  late SavedServersService saved;
  late PhoneRigConnectionDevice device;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    saved = SavedServersService(random: Random(1));
    device = PhoneRigConnectionDevice(
      connection: () => throw StateError('the lookup reads no connection'),
      savedServers: () => saved,
    );
  });

  Future<void> addRow({
    String host = '10.0.0.5',
    String scheme = 'http',
    String? token = 'tok',
    String? pin = 'ab12',
    String? relayUrl,
  }) => saved.add(
    displayName: 'Rig',
    host: host,
    port: 8080,
    scheme: scheme,
    authToken: token,
    pinnedFingerprint: pin,
    relayUrl: relayUrl,
    relayApplianceId: relayUrl == null ? null : 'abcd-efgh-ijkl',
  );

  Future<SavedPairing?> lookUp({
    String host = '10.0.0.5',
    String scheme = 'http',
  }) => device.savedPairingFor(host: host, port: 8080, scheme: scheme);

  test('a direct row with a token and a pin is answered', () async {
    await addRow();
    final pairing = await lookUp();
    expect(pairing, isNotNull);
    expect(pairing!.token, 'tok');
    expect(pairing.fingerprint, 'ab12');
  });

  test('another scheme, no pin or no token answers nothing', () async {
    await addRow(scheme: 'https');
    expect(await lookUp(), isNull);
    await addRow(host: '10.0.0.6', pin: null);
    expect(await lookUp(host: '10.0.0.6'), isNull);
    await addRow(host: '10.0.0.7', token: null);
    expect(await lookUp(host: '10.0.0.7'), isNull);
  });

  test('a relay row is never answered', () async {
    await addRow(host: '127.0.0.1', relayUrl: 'wss://relay.example');
    expect(await lookUp(host: '127.0.0.1'), isNull);
  });

  test('a saved row that paired again on tap keeps the new token, for this '
      'link and the next start-up search', () async {
    await addRow(token: null);
    final row = (await saved.loadAll()).single;

    await device.rememberLinked(
      DiscoveredServer(
        host: '10.0.0.5',
        webPort: 8080,
        name: 'NYX',
        authToken: 'paired-on-tap',
      ),
      savedServerId: row.id,
    );

    expect(await saved.tokenFor(row.id), 'paired-on-tap');
    expect((await saved.current())?.authToken, 'paired-on-tap');
    final after = (await saved.loadAll()).single;
    expect(after.displayName, 'Rig');
    expect(after.lastConnectedAt, isNotNull);
  });
}
