// A process killed while PostSessionIntegrationService integrates is reported
// at the next start: the service keeps the in-flight marker for the length of
// the integration, and the start-up recovery reads it.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/daos/calibration_tags_dao.dart';
import 'package:skotiq_core/src/database/daos/flat_library_dao.dart';
import 'package:skotiq_core/src/database/daos/integrated_masters_dao.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/database/integration_stage_marker.dart';
import 'package:skotiq_core/src/database/sqlite_busy.dart';
import 'package:skotiq_core/src/models/imaging/integration_settings.dart';
import 'package:skotiq_core/src/services/calibration_library_service.dart';
import 'package:skotiq_core/src/services/post_session_integration_service.dart';

import '../database/recovered_database.dart';
import 'post_session_integration_service_test.dart' show FakePostSessionSeam;

void main() {
  late Directory dir;
  late File dbFile;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skotiq_integ_marker_');
    dbFile = File('${dir.path}/skotiq.db');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  SkotiqDatabase open() =>
      RecoveredDatabase(NativeDatabase(dbFile, setup: applySqliteBusyTimeout));

  Future<({SkotiqDatabase db, PostSessionIntegrationService service})>
  serviceOn(FakePostSessionSeam seam) async {
    final db = open();
    final service = PostSessionIntegrationService(
      mastersDao: IntegratedMastersDao(db),
      calibrationLibrary: CalibrationLibraryService(
        db: db,
        flatLibraryDao: FlatLibraryDao(db),
        tagsDao: CalibrationTagsDao(db),
      ),
      seam: seam,
      databaseDirectory: () async => dir,
    );
    return (db: db, service: service);
  }

  Future<DbCapturedImage> sub(SkotiqDatabase db, int sessionId) async {
    final id = await db
        .into(db.capturedImages)
        .insert(
          CapturedImagesCompanion.insert(
            filePath: '${dir.path}/l_1.fits',
            fileName: 'l_1.fits',
            frameType: const Value('light'),
            exposureDuration: 120.0,
            capturedAt: DateTime(2026, 6, 7, 22),
            sessionId: Value(sessionId),
            filter: const Value('L'),
            isAccepted: const Value(true),
          ),
        );
    return (await db.imagesDao.getImageById(id))!;
  }

  Future<int> session(SkotiqDatabase db) => db.customInsert(
    'INSERT INTO imaging_sessions(start_time, status) VALUES (?, ?)',
    variables: [
      const Variable<int>(1780000000),
      const Variable<String>('completed'),
    ],
  );

  test(
    'an integration killed part-way is reported at the next start',
    () async {
      final seam = FakePostSessionSeam()
        ..integrateHold = Completer<void>().future;
      final (:db, :service) = await serviceOn(seam);
      final sessionId = await session(db);
      final subs = [await sub(db, sessionId)];

      unawaited(
        service.integrate(
          subs: subs,
          settings: IntegrationSettings.defaults,
          targetName: 'M31',
          outputFitsPathBuilder: (bucket) => '${dir.path}/M31_$bucket.fits',
        ),
      );
      while (seam.integrateCalls.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await db.close();

      final next = open();
      addTearDown(next.close);
      final events = await next
          .customSelect(
            'SELECT event_type FROM narrator_events WHERE session_id = ?',
            variables: [Variable<int>(sessionId)],
          )
          .get();
      expect(events.map((e) => e.data['event_type']), [
        kInterruptedPassEventType,
      ]);
      expect(await integrationMarkerFile(dir).exists(), isFalse);
    },
  );

  test('an integration that ends leaves no marker', () async {
    final seam = FakePostSessionSeam();
    final (:db, :service) = await serviceOn(seam);
    addTearDown(db.close);
    final sessionId = await session(db);

    await service.integrate(
      subs: [await sub(db, sessionId)],
      settings: IntegrationSettings.defaults,
      outputFitsPathBuilder: (bucket) => '${dir.path}/M31_$bucket.fits',
    );

    expect(seam.integrateCalls, hasLength(1));
    expect(await integrationMarkerFile(dir).exists(), isFalse);
  });
}
