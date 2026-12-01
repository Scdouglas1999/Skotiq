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
  group('NetworkBackend cover/calibrator control', () {
    test('every cover command sends the server-required deviceId', () async {
      final fake = FakeNetworkClient()
        ..setDefaultResponse(body: '{"status":"ok"}');
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      await backend.coverOpen('cover-1');
      await backend.coverClose('cover-1');
      await backend.calibratorOn('cover-1', 91);
      await backend.calibratorOff('cover-1');

      expect(fake.requests, hasLength(4));
      for (final request in fake.requests) {
        final body = jsonDecode(request.body!) as Map<String, dynamic>;
        expect(
          body['deviceId'],
          'cover-1',
          reason: '${request.path} must address the connected accessory',
        );
      }
      expect(
        jsonDecode(
          fake.requestsFor('/api/cover/calibrator-on').single.body!,
        )['brightness'],
        91,
      );
    });

    test('status request is scoped to the connected device', () async {
      final fake = FakeNetworkClient()
        ..setResponse(
          '/api/cover/status',
          body: jsonEncode(
            const CoverCalibratorStatusAnswer(
              connected: true,
              deviceId: 'cover-2',
              deviceName: 'Flip-flat',
              coverState: 'open',
              calibratorState: 'notPresent',
              brightness: 0,
              maxBrightness: 255,
            ).toJson(),
          ),
        );
      final backend = _backend(fake);
      addTearDown(backend.dispose);

      final status = await backend.remoteHost!.devices.getCoverStatus(
        'cover-2',
      );

      expect(status.connected, isTrue);
      expect(status.hasCover, isTrue);
      expect(status.hasCalibrator, isFalse);
      expect(
        fake.requestsFor('/api/cover/status').single.url.queryParameters,
        containsPair('deviceId', 'cover-2'),
      );
    });
  });
}
