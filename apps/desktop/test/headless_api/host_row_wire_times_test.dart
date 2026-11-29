// Session, target and sequence rows carry their times as wire times, the
// form a linked client reads them in.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/analytics_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/sequence_management_handlers.dart';
import 'package:skotiq_desktop/headless_api/handlers/target_handlers.dart';
import 'package:skotiq_remote_protocol/codec.dart';

void main() {
  final start = DateTime.utc(2026, 8, 17, 21, 30);
  final end = DateTime.utc(2026, 8, 18, 4, 15);

  late SkotiqDatabase database;
  late ProviderContainer container;

  setUp(() async {
    database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    await database
        .into(database.targets)
        .insert(
          TargetsCompanion.insert(
            name: 'M31',
            ra: 10.68,
            dec: 41.27,
            createdAt: Value(start),
            updatedAt: Value(end),
          ),
        );
    await database
        .into(database.sequences)
        .insert(
          SequencesCompanion.insert(
            name: 'LRGB',
            createdAt: Value(start),
            updatedAt: Value(end),
          ),
        );
    await database
        .into(database.imagingSessions)
        .insert(
          ImagingSessionsCompanion.insert(
            name: const Value('night'),
            startTime: start,
            endTime: Value(end),
          ),
        );
  });

  tearDown(() async {
    container.dispose();
    await database.close();
  });

  Future<Map<String, Object?>> firstRow(
    Future<Response> response,
    String envelope,
  ) async {
    final body = jsonDecode(await (await response).readAsString()) as Map;
    return ((body[envelope] as List).first as Map).cast<String, Object?>();
  }

  void expectWireTime(Object? value, DateTime instant) {
    expect(value, isA<String>());
    expect(value as String, endsWith('Z'));
    expect(parseWireTime(value).isAtSameMomentAs(instant), isTrue);
  }

  Request get(String path) =>
      Request('GET', Uri.parse('http://localhost$path'));

  test('a session row sends its start and end as wire times', () async {
    final row = await firstRow(
      AnalyticsHandlers(container).handleGetAllSessions(get('/api/sessions')),
      'sessions',
    );
    expectWireTime(row['startTime'], start);
    expectWireTime(row['endTime'], end);
  });

  test('a target row sends its times as wire times', () async {
    final row = await firstRow(
      TargetHandlers(container).handleGetAllTargets(get('/api/targets')),
      'targets',
    );
    expectWireTime(row['createdAt'], start);
    expectWireTime(row['updatedAt'], end);
  });

  test('a sequence row sends its times as wire times', () async {
    final row = await firstRow(
      SequenceManagementHandlers(
        container,
      ).handleGetAllSequences(get('/api/sequence-management/sequences')),
      'sequences',
    );
    expectWireTime(row['createdAt'], start);
    expectWireTime(row['updatedAt'], end);
  });
}
