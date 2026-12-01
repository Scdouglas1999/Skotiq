// A session row crosses the link through the row's own codec: the host sends
// its times as wire times (UTC with a `Z`), and the client reads back the row
// the host holds.

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_remote_protocol/codec.dart';

void main() {
  group('imaging session link row', () {
    final start = DateTime.utc(2026, 8, 10, 22, 15, 30);
    final end = DateTime.utc(2026, 8, 11, 4, 30);
    final session = ImagingSession(
      id: 7,
      name: 'M42',
      profileId: 2,
      targetId: 3,
      startTime: start.toLocal(),
      endTime: end.toLocal(),
      totalExposures: 14,
      successfulExposures: 12,
      failedExposures: 2,
      totalIntegrationSecs: 3600.0,
      avgTemperature: -4.5,
      avgHumidity: 61,
      avgSeeing: 2.1,
      avgHfr: 2.4,
      avgGuidingRms: 0.6,
      autofocusCount: 3,
      notes: 'clear',
      status: 'completed',
      sequenceId: 9,
      equipmentSnapshot: '{"camera":"ASI2600"}',
    );

    test('the client reads back the row the host sent', () {
      final wire = imagingSessionToWire(session);
      expect(wire['startTime'], start.toWireTime());
      expect(wire['endTime'], end.toWireTime());

      final read = imagingSessionFromWire(wire);
      expect(read.startTime.isAtSameMomentAs(start), isTrue);
      expect(read.endTime!.isAtSameMomentAs(end), isTrue);
      expect(
        read.copyWith(
          startTime: session.startTime,
          endTime: Value(session.endTime),
        ),
        session,
      );
    });

    test('an open session has no end time', () {
      final read = imagingSessionFromWire(
        imagingSessionToWire(session.copyWith(endTime: const Value(null))),
      );
      expect(read.endTime, isNull);
    });

    test('refuses a start time that is not a wire time', () {
      final wire = imagingSessionToWire(session);
      expect(
        () => imagingSessionFromWire({
          ...wire,
          'startTime': start.millisecondsSinceEpoch,
        }),
        throwsFormatException,
      );
      expect(
        () => imagingSessionFromWire({...wire, 'startTime': 'later'}),
        throwsFormatException,
      );
    });

    test('refuses a row missing a column', () {
      final wire = imagingSessionToWire(session)..remove('totalExposures');
      expect(() => imagingSessionFromWire(wire), throwsFormatException);
    });
  });
}
