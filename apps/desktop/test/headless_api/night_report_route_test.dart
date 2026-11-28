// The Report tab's night report over the real server with real tokens: the
// host answers an admin link with the report its own Report tab shows, built
// from its own subs; a lesser link is refused.

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/auth_policy.dart';
import 'package:skotiq_desktop/headless_api_server.dart';

class _MockProfileSettingsBackend extends Mock
    implements ProfileSettingsBackend {}

void main() {
  late SkotiqDatabase db;
  late ProviderContainer container;
  late HeadlessApiServer server;
  late HttpClient client;
  late int sessionId;

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    sessionId = await db
        .into(db.imagingSessions)
        .insert(
          ImagingSessionsCompanion.insert(startTime: DateTime.utc(2026, 6, 7)),
        );
    // A clean dew collapse: HFR jumps at sub 6 and stars halve.
    for (var i = 0; i < 12; i++) {
      await db
          .into(db.capturedImages)
          .insert(
            CapturedImagesCompanion.insert(
              filePath: '/lights/sub_$i.fits',
              fileName: 'sub_$i.fits',
              frameType: const Value('light'),
              exposureDuration: 120.0,
              capturedAt: DateTime.utc(
                2026,
                6,
                7,
                22,
              ).add(Duration(minutes: i)),
              sessionId: Value(sessionId),
              binX: const Value(1),
              binY: const Value(1),
              hfr: Value(i < 6 ? 2.0 : 4.6),
              starCount: Value(i < 6 ? 1500 : 500),
              isAccepted: const Value(true),
            ),
          );
    }
    final profileBackend = _MockProfileSettingsBackend();
    when(() => profileBackend.getLocation()).thenAnswer((_) async => null);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        profileSettingsBackendProvider.overrideWithValue(profileBackend),
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: '6.0.0', buildNumber: 1),
        ),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: container,
      bindLocalOnly: true,
      authToken: 'admin-token',
      scopedAuthTokens: const {
        'control-token': HeadlessTokenScope.control,
        'view-token': HeadlessTokenScope.view,
      },
      webSocketHeartbeatInterval: const Duration(hours: 1),
      webSocketHeartbeatTimeout: const Duration(hours: 2),
    );
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    container.dispose();
    await db.close();
  });

  Future<(int, Map<String, dynamic>, String)> get(
    String token,
    String path,
  ) async {
    final request = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.actualPort}$path'),
    );
    request.headers.set('x-skotiq-version', '6.0.0');
    request.headers.set('Authorization', 'Bearer $token');
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    final decoded = text.isEmpty ? null : jsonDecode(text);
    return (
      response.statusCode,
      decoded is Map<String, dynamic> ? decoded : <String, dynamic>{},
      text,
    );
  }

  Future<int> storedReports() async =>
      (await NightReportsDao(db).getForSession(sessionId)).length;

  test('an admin link gets the report the host keeps for the night', () async {
    final path = '/api/post-session/night-report/$sessionId';
    final (status, body, text) = await get('admin-token', path);
    expect(status, HttpStatus.ok);
    expect(text, isNot(contains('/lights/')), reason: 'no host file path');
    final report = NightReport.fromJson(body['report'] as Map<String, dynamic>);
    expect(report.sessionId, sessionId);
    expect(report.findings.map((f) => f.id), contains('dew_hfr_collapse'));
    expect(await storedReports(), 1, reason: 'computed once and stored');

    final (_, again, _) = await get('admin-token', path);
    expect(
      (again['report'] as Map)['headline'],
      report.headline,
      reason: 'the stored one is fresh',
    );
    expect(await storedReports(), 1);

    final (recomputed, _, _) = await get('admin-token', '$path?recompute=true');
    expect(recomputed, HttpStatus.ok);
    expect(await storedReports(), 2);
  });

  test('a control or view link is refused', () async {
    for (final token in const ['control-token', 'view-token']) {
      final (status, _, _) = await get(
        token,
        '/api/post-session/night-report/$sessionId',
      );
      expect(status, HttpStatus.forbidden);
    }
    expect(await storedReports(), 0);
  });

  test('a session id that is not a number is refused', () async {
    final (status, _, _) = await get(
      'admin-token',
      '/api/post-session/night-report/last',
    );
    expect(status, HttpStatus.badRequest);
  });

  test(
    'a session the host does not have is not found and stores nothing',
    () async {
      final (status, _, _) = await get(
        'admin-token',
        '/api/post-session/night-report/999999',
      );
      expect(status, HttpStatus.notFound);
      expect(await NightReportsDao(db).getForSession(999999), isEmpty);
    },
  );
}
