// A linked client reads the host's forensic records through the real routes:
// the host writes each record with its wire body and the network backend reads
// it back field for field.

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/handlers/forensics_handlers.dart';

import 'handler_test_helpers.dart';

class _LoopbackHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a linked client reads the host forensic records', () async {
    final database = SkotiqDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final host = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(host.dispose);
    final imageId = await database.imagesDao.insertFrame(
      FrameRow(
        filePath: '/captures/Reject/m31_L_0002.fits',
        frameType: FrameType.light,
        exposureDuration: 120,
        capturedAt: DateTime.utc(2026, 11, 30, 3),
        isAccepted: false,
        producingNodeId: 'exposure-1',
      ),
    );
    final stored = await host
        .read(forensicsServiceProvider)
        .recordRejection(
          capturedImageId: imageId,
          sessionId: '3',
          sequenceRunId: 12,
          nodeId: 'exposure-1',
          frameIndex: 2,
          totalFrames: 20,
          rejectPath: '/captures/Reject/m31_L_0002.fits',
          reason: 'star count 15 below minimum 80',
          causeLabel: LikelyCause.cloudPassage.label,
          evidence: const ['Sky brightness dropped 0.70 mag in last 60s'],
          environment: const ForensicEnvironment(
            cloudCoverPercent: 78,
            sensorTempC: -10,
          ),
          hfr: 2.1,
          eccentricity: 0.4,
          starCount: 15,
        );
    final handlers = ForensicsHandlers(host);
    final server = await shelf_io.serve(
      (request) => translateHandlerErrors(switch (request.url.pathSegments) {
        ['api', 'forensics', 'captured-images', final id] =>
          handlers.handleForCapturedImage(request, id),
        ['api', 'forensics', 'sessions', final id] => handlers.handleForSession(
          request,
          id,
        ),
        _ => throw StateError('unexpected ${request.url}'),
      }),
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));

    await HttpOverrides.runWithHttpOverrides(() async {
      final client = NetworkBackend(
        serverHost: '127.0.0.1',
        serverPort: server.port,
        webSocketPort: server.port,
        autoConnectWebSocket: false,
      );
      addTearDown(client.dispose);

      final record = await client.remoteHost!.forensics.loadForCapturedImage(
        imageId,
      );
      expect(record, isNotNull);
      expect(record!.id, stored.id);
      expect(record.capturedImageId, imageId);
      expect(record.sessionId, '3');
      expect(record.sequenceRunId, 12);
      expect(record.nodeId, 'exposure-1');
      expect(record.frameIndex, 2);
      expect(record.totalFrames, 20);
      expect(record.rejectPath, '/captures/Reject/m31_L_0002.fits');
      expect(record.reason, 'star count 15 below minimum 80');
      expect(record.likelyCause, LikelyCause.cloudPassage);
      expect(record.evidence, ['Sky brightness dropped 0.70 mag in last 60s']);
      expect(record.environment.cloudCoverPercent, 78);
      expect(record.environment.sensorTempC, -10);
      expect(record.hfr, 2.1);
      expect(record.eccentricity, 0.4);
      expect(record.starCount, 15);
      expect(
        record.createdAt.millisecondsSinceEpoch,
        stored.createdAt.millisecondsSinceEpoch ~/ 1000 * 1000,
      );

      expect(
        await client.remoteHost!.forensics.loadForCapturedImage(imageId + 1),
        isNull,
      );
      final session = await client.remoteHost!.forensics.loadRecentForSession(
        '3',
      );
      expect(session.map((r) => r.id), [stored.id]);
      expect(
        await client.remoteHost!.forensics.loadRecentForSession('4'),
        isEmpty,
      );
    }, _LoopbackHttp());
  });
}
