// A linked client reads the host's calibration backlog: the groups of
// captured darks, biases and flats that wait for a master.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend.dart';

import '../fakes/fakes.dart';

void main() {
  test('the client reads the groups the host sends', () async {
    final sent = RemoteCalibrationBacklogGroup(
      key: 'flat|L|100|10|1x1|2026-12-01',
      kind: 'flat',
      filter: 'L',
      gain: 100,
      offset: 10,
      binX: 1,
      binY: 1,
      night: '2026-12-01',
      lastCapturedAt: DateTime.utc(2026, 12, 2, 4, 30),
      frameIds: const [7, 8, 9],
      buildable: true,
      missingFiles: 0,
      scheduled: true,
    );
    final fake = FakeNetworkClient()
      ..setResponse(
        '/api/calibration-library/backlog',
        body: jsonEncode({
          'groups': [sent.toJson()],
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

    final groups = await backend.getCalibrationBacklog();

    expect(groups.single.toJson(), sent.toJson());
    expect(
      groups.single.lastCapturedAt.isAtSameMomentAs(sent.lastCapturedAt),
      isTrue,
    );
  });
}
