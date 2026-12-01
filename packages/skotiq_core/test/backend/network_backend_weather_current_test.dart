// A linked client reads the host weather device's wind from the field that
// names its unit, m/s, the unit the device state holds.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';

import '../fakes/fakes.dart';

void main() {
  test('wind reads from windSpeedMps', () async {
    final fake = FakeNetworkClient()
      ..setResponse(
        '/api/weather/current',
        method: 'GET',
        body: jsonEncode({
          'hardwareConnected': true,
          'deviceId': 'weather-1',
          'windSpeedMps': 10.0,
          'windSpeedKph': 36.0,
          'temperature': 4.5,
        }),
      );
    final backend = NetworkBackend(
      serverHost: 'example.invalid',
      serverPort: 8080,
      webSocketPort: 8080,
      httpClient: fake,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);

    final conditions = await backend.getHardwareWeatherConditions('weather-1');

    expect(conditions.windSpeed, 10.0);
    expect(conditions.temperature, 4.5);
  });
}
