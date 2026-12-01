import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';

import '../harness/in_time_zone.dart';

void main() => testsInTimeZone(
  'test/backend/stacking_saved_result_zone_test.dart',
  _savedResult,
);

void _savedResult() {
  test('a saved stack time without an offset is UTC', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'result': {
            'id': 1,
            'width': 100,
            'height': 80,
            'framesStacked': 4,
            'framesAttempted': 5,
            'channels': 1,
            'isColor': false,
            'createdAt': '2026-11-12T01:09:15.000',
            'previewAvailable': false,
            'integrationSecs': 1200.0,
            'avgAlignmentResidual': 0.4,
          },
        }),
      );
      await request.response.close();
    });
    final backend = NetworkBackend(
      serverHost: InternetAddress.loopbackIPv4.address,
      serverPort: server.port,
      autoConnectWebSocket: false,
    );
    addTearDown(backend.dispose);

    final saved = await backend.remoteHost!.liveStack.stackingGetSavedResult(1);
    expect(
      saved.result.createdAt.isAtSameMomentAs(
        DateTime.utc(2026, 11, 12, 1, 9, 15),
      ),
      isTrue,
    );
  });
}
