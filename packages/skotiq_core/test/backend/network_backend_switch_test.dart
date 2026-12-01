// Tests for the remote switch-control request shapes on [NetworkBackend].
//
// The host's `POST /api/switch/set` requires a `deviceId`, and
// `GET /api/switch/status` answers one device's channels only for a
// `deviceId`. All HTTP is served by the MockClient-backed FakeNetworkClient.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';
import 'package:skotiq_core/src/backend/remote_host.dart';

import '../fakes/fakes.dart';

NetworkBackend _backend(FakeNetworkClient fake) => NetworkBackend(
  serverHost: 'example.invalid',
  serverPort: 8080,
  webSocketPort: 8080,
  httpClient: fake,
  autoConnectWebSocket: false,
);

void main() {
  group('NetworkBackend switch control', () {
    test('getSwitchStatus scopes to the device via ?deviceId=', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/switch/status',
          method: 'GET',
          body: jsonEncode(
            const SwitchDeviceStatus(
              deviceId: 'sim_switch_1',
              deviceName: 'Sim switch',
              switchCount: 1,
              switches: [
                SwitchChannelReading(
                  id: 0,
                  name: 'Dew A',
                  description: '',
                  isBoolean: true,
                  reading: 1,
                  canWrite: true,
                ),
              ],
            ).toJson(),
          ),
        );
      final backend = _backend(fake);

      final status = await backend.remoteHost!.devices.getSwitchStatus(
        deviceId: 'sim_switch_1',
      );

      expect(status.switchCount, 1);
      expect(status.switches.single.name, 'Dew A');
      expect(status.switches.single.reading, 1);
      final req = fake.requestsFor('/api/switch/status').single;
      expect(req.method, 'GET');
      expect(req.url.queryParameters['deviceId'], 'sim_switch_1');
    });

    test('setSwitch sends deviceId + switchId + value (server requires '
        'deviceId)', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/switch/set',
          method: 'POST',
          body: '{"status":"ok"}',
        );
      final backend = _backend(fake);

      await backend.remoteHost!.devices.setSwitch(
        deviceId: 'sim_switch_1',
        switchId: 2,
        value: true,
      );

      final req = fake.requestsFor('/api/switch/set').single;
      expect(req.method, 'POST');
      final body = jsonDecode(req.body!) as Map<String, dynamic>;
      expect(body['deviceId'], 'sim_switch_1');
      expect(body['switchId'], 2);
      expect(body['value'], true);
    });
  });
}
