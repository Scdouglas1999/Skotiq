import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/analytics_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/db_read_handlers.dart';

import '../../../../packages/skotiq_core/test/harness/in_time_zone.dart';

void main() => testsInTimeZone(
  'test/headless_api/host_request_times_zone_test.dart',
  _requests,
);

void _requests() {
  test('a notes-journal time without an offset is UTC', () async {
    final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    final response = await DbReadHandlers(container).handleCreateObservationLog(
      Request(
        'POST',
        Uri.parse('http://localhost/api/notes-journal'),
        body: jsonEncode({
          'timestamp': '2026-07-13T01:02:03.000',
          'objectName': 'M31',
          'objectType': 'galaxy',
          'catalogId': 'M31',
          'ra': 0.7,
          'dec': 41.3,
          'rating': 5,
          'notes': '',
        }),
      ),
    );
    expect(response.statusCode, 200);
    final log = (await database.observationLogsDao.getAllLogs()).single;
    expect(
      log.timestamp.isAtSameMomentAs(DateTime.utc(2026, 7, 13, 1, 2, 3)),
      isTrue,
    );
  });

  test('a range date without an offset is UTC', () async {
    final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    for (final start in [
      DateTime.utc(2026, 6, 30, 20),
      DateTime.utc(2026, 7, 15),
    ]) {
      await database
          .into(database.imagingSessions)
          .insert(
            ImagingSessionsCompanion.insert(
              startTime: start,
              totalExposures: const Value(1),
            ),
          );
    }

    final response = await AnalyticsHandlers(container)
        .handleGetAnalyticsSummary(
          Request(
            'GET',
            Uri.parse(
              'http://localhost/api/analytics/summary?'
              'startDate=2026-07-01T00%3A00%3A00',
            ),
          ),
        );
    final summary =
        (jsonDecode(await response.readAsString()) as Map)['summary'] as Map;
    expect(summary['sessionsInRange'], 1);
  });
}
