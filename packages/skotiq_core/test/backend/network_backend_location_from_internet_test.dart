import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/backend.dart';

void main() {
  NetworkBackend answering(Map<String, Object?> body) {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/location');
      return http.Response(
        jsonEncode(body),
        200,
        headers: const {'content-type': 'application/json'},
      );
    });
    final backend = NetworkBackend(
      serverHost: 'example.invalid',
      httpClient: client,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);
    return backend;
  }

  test('the host internet location reads as the host wrote it', () async {
    final location = await answering({
      'latitude': 41.5,
      'longitude': -72.25,
      'elevation': 120.0,
    }).getLocationFromInternet();

    expect(
      (location.latitude, location.longitude, location.elevation),
      (41.5, -72.25, 120.0),
    );
  });

  test('an internet location without coordinates is refused, never read as '
      '0, 0', () async {
    await expectLater(
      answering({'elevation': 120.0}).getLocationFromInternet(),
      throwsFormatException,
    );
  });
}
