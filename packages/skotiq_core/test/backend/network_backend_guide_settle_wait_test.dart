// A linked client's start of guiding and its dither answer only once the
// host's guider settled, so they wait past the usual request timeout.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';

NetworkBackend _backendAnsweringAfter(Duration delay) => NetworkBackend(
  serverHost: 'example.invalid',
  serverPort: 8080,
  webSocketPort: 8080,
  requestTimeout: const Duration(milliseconds: 50),
  httpClient: MockClient((_) async {
    await Future<void>.delayed(delay);
    return http.Response(
      '{"status":"ok"}',
      200,
      headers: {'content-type': 'application/json'},
    );
  }),
  autoConnectWebSocket: false,
);

void main() {
  test('start guiding waits for the host to settle', () async {
    final backend = _backendAnsweringAfter(const Duration(milliseconds: 300));
    addTearDown(backend.dispose);

    await backend.guiderStartGuiding(
      settlePixels: 1.5,
      settleTime: 0,
      settleTimeout: 1,
    );
  });

  test('a dither waits for the host to settle', () async {
    final backend = _backendAnsweringAfter(const Duration(milliseconds: 300));
    addTearDown(backend.dispose);

    await backend.guiderDither(
      amount: 3,
      settlePixels: 1.5,
      settleTime: 0,
      settleTimeout: 1,
    );
  });
}
