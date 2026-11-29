// The host sends a session's times as wire times (UTC with a `Z`); the client
// reads them as the same instants.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/backend/network_backend/host_data/wire_rows.dart';
import 'package:skotiq_remote_protocol/codec.dart';

void main() {
  group('imagingSessionFromWireJson', () {
    final start = DateTime.utc(2026, 8, 10, 22, 15, 30);

    test('decodes the host row, defaulting the fields it may omit', () {
      final session = imagingSessionFromWireJson({
        'id': 7,
        'name': 'M42',
        'profileId': 2,
        'targetId': 3,
        'startTime': start.toWireTime(),
        'endTime': null,
        'successfulExposures': 12,
        'totalIntegrationSecs': 3600.0,
        'avgHfr': 2.4,
        'sequenceId': 9,
      });

      expect(session.id, 7);
      expect(session.name, 'M42');
      expect(session.profileId, 2);
      expect(session.targetId, 3);
      expect(session.startTime.isAtSameMomentAs(start), isTrue);
      expect(session.endTime, isNull);
      expect(session.successfulExposures, 12);
      expect(session.totalExposures, 0);
      expect(session.failedExposures, 0);
      expect(session.totalIntegrationSecs, 3600.0);
      expect(session.avgHfr, 2.4);
      expect(session.autofocusCount, 0);
      expect(session.status, 'completed');
      expect(session.sequenceId, 9);
    });

    test('reads start and end as the instants the host wrote', () {
      final end = DateTime.utc(2026, 8, 11, 4, 30);
      final session = imagingSessionFromWireJson({
        'id': 1,
        'startTime': start.toLocal().toWireTime(),
        'endTime': end.toWireTime(),
      });

      expect(session.startTime.isAtSameMomentAs(start), isTrue);
      expect(session.endTime!.isAtSameMomentAs(end), isTrue);
    });

    test('refuses a start time that is not a wire time', () {
      expect(
        () => imagingSessionFromWireJson({
          'id': 1,
          'startTime': start.millisecondsSinceEpoch,
        }),
        throwsFormatException,
      );
      expect(
        () => imagingSessionFromWireJson({'id': 1, 'startTime': 'later'}),
        throwsFormatException,
      );
    });
  });
}
