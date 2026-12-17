import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_core/src/database/daos/calibration_tags_dao.dart';
import 'package:skotiq_core/src/database/daos/dark_library_dao.dart';
import 'package:skotiq_core/src/database/daos/flat_library_dao.dart';
import 'package:skotiq_core/src/database/daos/settings_dao.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/models/calibration/calibration_library_models.dart';
import 'package:skotiq_core/src/services/calibration_backlog_service.dart';
import 'package:skotiq_core/src/services/calibration_library_service.dart';
import 'package:skotiq_core/src/services/calibration_master_builder.dart';
import 'package:skotiq_core/src/services/dark_library_service.dart';
import 'package:skotiq_core/src/services/flat_library_service.dart';
import 'package:skotiq_core/src/services/frame_header.dart';

import 'post_session_integration_service_test.dart' show FakePostSessionSeam;
import 'package:skotiq_core/src/providers/calibration_backlog_service_provider.dart';

void main() {
  late Directory tmp;
  late SkotiqDatabase db;
  late DarkLibraryDao darkDao;
  late FlatLibraryDao flatDao;
  late FakePostSessionSeam seam;
  late List<CalibrationMasterBuildRequest> masterCalls;
  late CalibrationBacklogService service;
  final missing = <String>{};
  final headers = <String, FrameHeader>{};
  var existsInFlight = 0;
  var mostExistsInFlight = 0;

  CalibrationBacklogService makeService() => CalibrationBacklogService(
    db: db,
    library: CalibrationLibraryService(
      db: db,
      flatLibraryDao: flatDao,
      tagsDao: CalibrationTagsDao(db),
    ),
    darkLibrary: DarkLibraryService(darkDao),
    flatLibrary: FlatLibraryService(dao: flatDao, seam: seam),
    buildMaster: (request) async {
      masterCalls.add(request);
      return CalibrationMasterBuildResult(
        outputPath: request.outputPath,
        kind: request.kind,
        width: 4656,
        height: 3520,
        frameCount: request.framePaths.length - 1,
        leakingFrames: [request.framePaths.last],
        frameLevels: const [],
        leakBaseline: 0,
        leakThreshold: 0,
        masterMean: 500,
        rejectionFraction: 0.01,
        exposureSecs: request.kind == 'bias' ? 0.001 : 90,
        gain: 76,
        offset: 15,
        binX: 1,
        binY: 1,
        ccdTempMean: -10,
      );
    },
    settings: SettingsDao(db),
    fileExists: (path) async {
      existsInFlight++;
      if (existsInFlight > mostExistsInFlight) {
        mostExistsInFlight = existsInFlight;
      }
      await Future<void>.delayed(Duration.zero);
      existsInFlight--;
      return !missing.contains(path);
    },
    readHeader: (path) async => headers[path] ?? FrameHeader(const {}),
    temperatureToleranceC: () async => 2,
    now: () => DateTime(2026, 10, 25, 9),
  );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('backlog_test');
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    darkDao = DarkLibraryDao(db);
    flatDao = FlatLibraryDao(db);
    seam = FakePostSessionSeam();
    masterCalls = [];
    missing.clear();
    headers.clear();
    existsInFlight = 0;
    mostExistsInFlight = 0;
    service = makeService();
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<void> addFrames(
    String type,
    int count, {
    required DateTime start,
    double exposure = 90,
    String? filter,
    double? temp = -10,
    int gain = 76,
    int offset = 15,
    int bin = 1,
    String dir = 'Dark',
    List<double>? temps,
    double? setPoint,
    String? camera,
  }) async {
    for (var i = 0; i < count; i++) {
      final path = '${tmp.path}/$dir/${type}_${exposure}_${filter}_$i.fits';
      if (setPoint != null || camera != null) {
        headers[path] = FrameHeader({
          if (setPoint != null) 'SET-TEMP': setPoint,
          if (camera != null) 'INSTRUME': camera,
        });
      }
      await db
          .into(db.capturedImages)
          .insert(
            CapturedImagesCompanion.insert(
              filePath: path,
              fileName: path.split('/').last,
              frameType: Value(type),
              exposureDuration: exposure,
              capturedAt: start.add(Duration(seconds: 100 * i)),
              gain: Value(gain),
              offset: Value(offset),
              binX: Value(bin),
              binY: Value(bin),
              filter: Value(filter),
              sensorTemp: Value(temps == null ? temp : temps[i]),
            ),
          );
    }
  }

  List<double> spread(double from, double to, int count) => [
    for (var i = 0; i < count; i++)
      count == 1 ? from : from + (to - from) * i / (count - 1),
  ];

  Future<void> addMaster({
    required String frameType,
    required double exposure,
    required DateTime createdAt,
    double temp = -10,
  }) => darkDao.addEntry(
    DarkLibraryCompanion.insert(
      filePath: '/masters/$frameType$exposure.fits',
      exposureTime: exposure,
      frameType: Value(frameType),
      temperature: Value(temp),
      gain: const Value(76),
      offset: const Value(15),
      masterDarkPath: Value('/masters/$frameType$exposure.fits'),
      masterFrameCount: const Value(20),
      createdAt: Value(createdAt),
    ),
  );

  final night = DateTime(2026, 10, 22, 2);

  test('checks that the frames are on disk several at a time', () async {
    // One GET /api/calibration-library/backlog took 3.9 s on the rig's host
    // (2026-12-16); each frame's file was looked for only after the last.
    await addFrames('dark', 120, start: DateTime(2026, 10, 24, 23));
    final pending = await service.pending();
    expect(pending.single.frames, hasLength(120));
    expect(mostExistsInFlight, greaterThan(1));
  });

  test(
    'night-end uses only approved exact batches for matching lights',
    () async {
      await addFrames(
        'flat',
        3,
        start: night,
        filter: 'Ha',
        gain: 139,
        offset: 21,
      );
      await addFrames('flat', 3, start: night, filter: 'R');
      await addFrames(
        'light',
        2,
        start: night,
        filter: 'Ha',
        gain: 139,
        offset: 21,
      );
      final lights = (await db.imagesDao.getAllImages())
          .where((f) => f.frameType == 'light')
          .toList();
      expect(await service.scheduledForLights(lights), isEmpty);
      final ha = (await service.pending()).singleWhere((g) => g.filter == 'Ha');
      await service.scheduleFlat(ha, true);
      service = makeService();
      expect((await service.scheduledForLights(lights)).single.key, ha.key);
      await service.scheduleFlat(ha, false);
      expect(await service.scheduledForLights(lights), isEmpty);
      await service.scheduleFlat(ha, true);
      await service.dismiss(ha.key);
      expect(await service.scheduledForLights(lights), isEmpty);
    },
  );

  test(
    'new frames need renewed approval and competing batches need a choice',
    () async {
      await addFrames('flat', 3, start: night, filter: 'Ha');
      await addFrames('light', 2, start: night, filter: 'Ha');
      final lights = (await db.imagesDao.getAllImages())
          .where((f) => f.frameType == 'light')
          .toList();
      await service.scheduleFlat((await service.pending()).single, true);
      await addFrames('flat', 2, start: night, filter: 'Ha', dir: 'More');
      await expectLater(
        service.scheduledForLights(lights),
        throwsA(isA<CalibrationBacklogException>()),
      );
      await service.scheduleFlat((await service.pending()).single, true);
      await addFrames(
        'flat',
        3,
        start: night.add(const Duration(days: 1)),
        filter: 'Ha',
        dir: 'Other',
      );
      await service.scheduleFlat((await service.pending()).first, true);
      await expectLater(
        service.scheduledForLights(lights),
        throwsA(isA<CalibrationBacklogException>()),
      );
    },
  );

  test(
    'concurrent selections persist and unrelated masters do not cover approval',
    () async {
      await addFrames('flat', 3, start: night, filter: 'Ha');
      await addFrames('flat', 3, start: night, filter: 'L');
      await addFrames('light', 2, start: night, filter: 'Ha');
      final groups = await service.pending();
      await Future.wait(groups.map((g) => service.scheduleFlat(g, true)));
      expect(await service.scheduledFlats(), hasLength(2));
      await Future.wait([
        service.scheduleFlat(groups.first, false),
        service.scheduleFlat(groups.last, true),
      ]);
      expect((await service.scheduledFlats()).keys, [groups.last.key]);
      final ha = groups.singleWhere((g) => g.filter == 'Ha');
      await service.scheduleFlat(ha, true);
      await flatDao.addEntry(
        filePath: '/unrelated.fits',
        filter: 'Ha',
        gain: 76,
        offset: 15,
        createdAt: night.add(const Duration(days: 1)),
      );
      final lights = (await db.imagesDao.getAllImages())
          .where((f) => f.frameType == 'light')
          .toList();
      expect((await service.scheduledForLights(lights)).single.key, ha.key);
      expect(await service.scheduledMaster(ha), isNull);
    },
  );

  test('groups raw frames by kind, night, exposure and temperature', () async {
    await addFrames('dark', 20, start: night);
    await addFrames('dark', 20, start: night, exposure: 120);
    await addFrames('bias', 50, start: night, exposure: 0.001);
    // Same exposure, the cooler off: a separate master.
    await addFrames('dark', 3, start: night, temp: 20, dir: 'Warm');
    await addFrames('dark', 5, start: night.add(const Duration(days: 2)));

    final groups = await service.pending();

    expect(
      groups.map((g) => '${g.title}|${g.night}|${g.frames.length}').toSet(),
      {
        'Dark 90 s|2026-10-21|20',
        'Dark 120 s|2026-10-21|20',
        'Bias|2026-10-21|50',
        'Dark 90 s|2026-10-21|3',
        'Dark 90 s|2026-10-23|5',
      },
    );
    final warm = groups.firstWhere((g) => g.frames.length == 3);
    expect(warm.temperature, 20);
    expect(warm.settings, 'gain 76 · offset 15 · bin 1x1 · 20 °C');
    // Newest night first.
    expect(groups.first.night, '2026-10-23');
  });

  test('darks and bias group by the set-point their headers state, never '
      'by a temperature shared across set-points', () async {
    // The rig night of 2026-11-16: neighboring set-points whose sensor
    // readings overlap.
    final at = DateTime(2026, 11, 16, 4);
    for (final (setPoint, gain, bin, darks, bias) in [
      (-6.0, 600, 2, spread(-6.2, -5.0, 20), spread(-6.1, -5.9, 10)),
      (-4.0, 600, 2, spread(-6.0, -3.5, 20), spread(-4.1, -3.9, 4)),
      (0.0, 139, 1, spread(-0.6, 0.5, 20), spread(0.0, 0.1, 3)),
      (1.0, 139, 1, spread(0.2, 1.3, 20), spread(0.9, 1.1, 10)),
    ]) {
      for (final (type, exposure, temps) in [
        ('dark', 3.0, darks),
        ('bias', 0.001, bias),
      ]) {
        await addFrames(
          type,
          temps.length,
          start: at,
          exposure: exposure,
          gain: gain,
          offset: 21,
          bin: bin,
          dir: 'sp$setPoint',
          temps: temps,
          setPoint: setPoint,
        );
      }
    }

    final groups = await service.pending();

    expect(
      groups.map((g) => '${g.title} · ${g.settings} · ${g.frames.length}'),
      unorderedEquals([
        'Dark 3 s · gain 600 · offset 21 · bin 2x2 · -6 °C · 20',
        'Bias · gain 600 · offset 21 · bin 2x2 · -6 °C · 10',
        'Dark 3 s · gain 600 · offset 21 · bin 2x2 · -4 °C · 20',
        'Bias · gain 600 · offset 21 · bin 2x2 · -4 °C · 4',
        'Dark 3 s · gain 139 · offset 21 · bin 1x1 · 0 °C · 20',
        'Bias · gain 139 · offset 21 · bin 1x1 · 0 °C · 3',
        'Dark 3 s · gain 139 · offset 21 · bin 1x1 · 1 °C · 20',
        'Bias · gain 139 · offset 21 · bin 1x1 · 1 °C · 10',
      ]),
    );
  });

  test(
    'frames read off their set-point are shown with why and never built',
    () async {
      final at = DateTime(2026, 11, 15, 23, 27);
      // Darks taken while the sensor warmed from -10 °C toward a 1 °C
      // set-point, then a block taken at it.
      await addFrames(
        'dark',
        6,
        start: at,
        exposure: 3,
        gain: 139,
        offset: 21,
        dir: 'warming',
        temps: spread(-9.7, -5.5, 6),
        setPoint: 1,
      );

      final warming = (await service.pending()).single;

      expect(warming.frames, isEmpty);
      expect(warming.offSetPoint, hasLength(6));
      expect(warming.buildable, isFalse);
      expect(
        warming.offSetPointNote,
        '6 of 6 frames read too far from the 1 °C set-point; a master needs at '
        'least 2 at it',
      );

      await addFrames(
        'dark',
        5,
        start: at.add(const Duration(hours: 5)),
        exposure: 3,
        gain: 139,
        offset: 21,
        dir: 'at',
        temps: spread(0.2, 1.3, 5),
        setPoint: 1,
      );
      final both = (await service.pending()).single;
      expect(both.frames, hasLength(5));
      expect(
        both.offSetPointNote,
        '6 of 11 frames read too far from the 1 °C set-point and are left out '
        'of the master',
      );

      await service.build(both);

      expect(masterCalls.single.framePaths, [
        for (final f in both.frames) f.filePath,
      ]);
      expect(masterCalls.single.outputPath, contains('_p1C_'));
    },
  );

  test(
    'a master covers only its own set-point, and never when built off it',
    () async {
      await addFrames(
        'dark',
        6,
        start: night,
        exposure: 3,
        temps: spread(-6.2, -5.0, 6),
        setPoint: -6,
      );
      final minusSix = (await service.pending()).single;
      CalibrationMasterRecord master({
        required double setPoint,
        required double mean,
        String? offSetPoint,
      }) => CalibrationMasterRecord(
        type: CalibrationMasterType.dark,
        id: 1,
        filePath: '/m.fits',
        isMaster: true,
        exposureSeconds: 3,
        temperature: mean,
        setPointC: setPoint,
        gain: 76,
        offset: 15,
        offSetPoint: offSetPoint,
        createdAt: night.add(const Duration(days: 1)),
      );

      expect(
        CalibrationBacklogService.isCovered(minusSix, [
          master(setPoint: -6, mean: -5.6),
        ], 2),
        isTrue,
      );
      // The rig's -4 °C master read -4.75 on average, inside 2 °C of -6.
      expect(
        CalibrationBacklogService.isCovered(minusSix, [
          master(setPoint: -4, mean: -4.75),
        ], 2),
        isFalse,
      );
      expect(
        CalibrationBacklogService.isCovered(minusSix, [
          master(
            setPoint: -6,
            mean: -5.6,
            offSetPoint: 'Built from frames that read -9 °C on average',
          ),
        ], 2),
        isFalse,
      );
    },
  );

  test('frames of two cameras are never one group', () async {
    for (final camera in ['ZWO ASI2600MM Pro', 'ZWO ASI533MC Pro']) {
      await addFrames(
        'dark',
        4,
        start: night,
        setPoint: -10,
        camera: camera,
        dir: camera,
      );
      await addFrames(
        'flat',
        3,
        start: night,
        exposure: 1,
        filter: 'L',
        camera: camera,
        dir: camera,
      );
    }

    final groups = await service.pending();

    expect(
      groups.map((g) => '${g.title}|${g.camera}|${g.frames.length}').toSet(),
      {
        'Dark 90 s|ZWO ASI2600MM Pro|4',
        'Dark 90 s|ZWO ASI533MC Pro|4',
        'Flat L|ZWO ASI2600MM Pro|3',
        'Flat L|ZWO ASI533MC Pro|3',
      },
    );
    expect(groups.map((g) => g.key).toSet(), hasLength(4));
  });

  test('a master of another camera does not cover the frames; one of their '
      'camera, or naming none, does', () async {
    await addFrames(
      'dark',
      6,
      start: night,
      exposure: 3,
      setPoint: -10,
      camera: 'ZWO ASI2600MM Pro',
    );
    final group = (await service.pending()).single;
    CalibrationMasterRecord master(String? camera) => CalibrationMasterRecord(
      type: CalibrationMasterType.dark,
      id: 1,
      filePath: '/m.fits',
      isMaster: true,
      exposureSeconds: 3,
      temperature: -10,
      setPointC: -10,
      gain: 76,
      offset: 15,
      cameraId: camera,
      createdAt: night.add(const Duration(days: 1)),
    );

    expect(group.camera, 'ZWO ASI2600MM Pro');
    expect(
      CalibrationBacklogService.isCovered(group, [
        master('ZWO ASI1600MM Pro'),
      ], 2),
      isFalse,
    );
    for (final camera in ['ZWO ASI2600MM Pro', null]) {
      expect(
        CalibrationBacklogService.isCovered(group, [master(camera)], 2),
        isTrue,
        reason: 'master camera $camera',
      );
    }
  });

  test('a flat master covers flats of its filter by the filter-name rule; '
      'another bandwidth of the same band does not', () async {
    await addFrames('flat', 3, start: night, exposure: 2, filter: 'Ha 3nm');
    final group = (await service.pending()).single;
    CalibrationMasterRecord master(String filter) => CalibrationMasterRecord(
      type: CalibrationMasterType.flat,
      id: 1,
      filePath: '/flat.fits',
      isMaster: true,
      exposureSeconds: 2,
      gain: 76,
      offset: 15,
      filter: filter,
      createdAt: night.add(const Duration(days: 1)),
    );

    for (final filter in ['Ha 3nm', 'H-alpha 3nm', 'ha 3 nm']) {
      expect(
        CalibrationBacklogService.isCovered(group, [master(filter)], 2),
        isTrue,
        reason: 'master filter $filter',
      );
    }
    for (final filter in ['Ha 7nm', 'Ha', 'OIII 3nm']) {
      expect(
        CalibrationBacklogService.isCovered(group, [master(filter)], 2),
        isFalse,
        reason: 'master filter $filter',
      );
    }
  });

  test('a flat master of the flats\' camera, or naming none, covers them; '
      'one of another camera does not', () async {
    await addFrames(
      'flat',
      3,
      start: night,
      exposure: 2,
      filter: 'L',
      camera: 'ZWO ASI2600MM Pro',
    );
    final group = (await service.pending()).single;
    CalibrationMasterRecord master(String? camera) => CalibrationMasterRecord(
      type: CalibrationMasterType.flat,
      id: 1,
      filePath: '/flat.fits',
      isMaster: true,
      exposureSeconds: 2,
      gain: 76,
      offset: 15,
      filter: 'L',
      cameraId: camera,
      createdAt: night.add(const Duration(days: 1)),
    );

    expect(group.camera, 'ZWO ASI2600MM Pro');
    for (final camera in ['ZWO ASI2600MM Pro', null]) {
      expect(
        CalibrationBacklogService.isCovered(group, [master(camera)], 2),
        isTrue,
        reason: 'master camera $camera',
      );
    }
    expect(
      CalibrationBacklogService.isCovered(group, [
        master('ZWO ASI533MC Pro'),
      ], 2),
      isFalse,
    );
  });

  test(
    'a master built after the frames covers them; an older one does not',
    () async {
      await addFrames('dark', 20, start: night);
      await addFrames('bias', 50, start: night, exposure: 0.001);
      await addMaster(
        frameType: 'dark',
        exposure: 90,
        createdAt: night.add(const Duration(days: 2)),
        temp: -9.9,
      );
      await addMaster(
        frameType: 'bias',
        exposure: 0.001,
        createdAt: night.subtract(const Duration(days: 30)),
      );

      final groups = await service.pending();

      expect(groups.map((g) => g.title), ['Bias']);
    },
  );

  test('frames not on this computer are listed but cannot be built', () async {
    await addFrames('dark', 3, start: night);
    missing.add('${tmp.path}/Dark/dark_90.0_null_1.fits');

    final group = (await service.pending()).single;

    expect(group.missingFiles, 1);
    expect(group.buildable, isFalse);
    expect(
      () => service.build(group),
      throwsA(isA<CalibrationBacklogException>()),
    );
  });

  test('a dismissed group stays hidden', () async {
    await addFrames('dark', 3, start: night);
    final group = (await service.pending()).single;

    await service.dismiss(group.key);

    expect(await service.pending(), isEmpty);
  });

  test('building darks registers a master the matcher finds', () async {
    await addFrames('dark', 20, start: night);
    final group = (await service.pending()).single;

    final built = await service.build(group);

    expect(masterCalls.single.kind, 'dark');
    expect(masterCalls.single.framePaths, hasLength(20));
    // The frames were filed under `$tmp/Dark`; the master goes beside them.
    expect(
      p.normalize(masterCalls.single.outputPath),
      p.join(
        tmp.path,
        'Dark',
        'Masters',
        'MasterDark_90s_g76_o15_m10C_bin1_20261025-090000.fits',
      ),
    );
    expect(built.framesCombined, 19);
    expect(built.leftOut, hasLength(1));
    final row = await darkDao.getEntryById(built.libraryId);
    expect(row!.masterDarkPath, masterCalls.single.outputPath);
    expect(row.gain, 76);
    expect(await service.pending(), isEmpty);
  });

  test(
    'flats are bias-subtracted and filed under their filter and gain',
    () async {
      await addMaster(
        frameType: 'bias',
        exposure: 0.001,
        createdAt: night.subtract(const Duration(days: 1)),
      );
      await addFrames(
        'flat',
        15,
        start: night,
        exposure: 1.5,
        filter: 'Ha',
        dir: 'Flats',
      );
      final group = (await service.pending()).single;
      expect(group.title, 'Flat Ha');

      final built = await service.build(group);

      expect(
        seam.flatCalls.single['biasOrDarkFlat'],
        '/masters/bias0.001.fits',
      );
      expect(built.pedestalPath, '/masters/bias0.001.fits');
      final entry = await flatDao.getEntryById(built.libraryId);
      expect(entry!.filter, 'Ha');
      expect(entry.gain, 76);
      expect(entry.offset, 15);
      expect(entry.masterFrameCount, 15);
      expect(await service.pending(), isEmpty);
    },
  );

  test(
    'narrowband flats use their recorded gain, not the usual light preset',
    () async {
      await addMaster(frameType: 'bias', exposure: .001, createdAt: night);
      for (final filter in ['SII', 'OIII', 'Ha']) {
        await addFrames(
          'flat',
          20,
          start: night,
          exposure: .3,
          filter: filter,
          gain: filter == 'Ha' ? 139 : 76,
          offset: filter == 'Ha' ? 21 : 15,
        );
      }
      final groups = await service.pending();
      for (final filter in ['SII', 'OIII']) {
        final built = await service.build(
          groups.singleWhere((g) => g.filter == filter),
        );
        final entry = await flatDao.getEntryById(built.libraryId);
        expect(entry!.gain, 76);
        expect(entry.offset, 15);
      }
      await expectLater(
        service.build(groups.singleWhere((g) => g.filter == 'Ha')),
        throwsA(
          isA<CalibrationBacklogException>().having(
            (e) => e.message,
            'actionable capture settings',
            allOf(
              contains('gain 139, offset 21'),
              contains('recorded in the flats'),
              contains('dark-flat'),
            ),
          ),
        ),
      );
      expect(seam.flatCalls, hasLength(2));
    },
  );

  test('flats without a matching bias are refused with the reason', () async {
    await addFrames('flat', 15, start: night, exposure: 1.5, filter: 'L');
    final group = (await service.pending()).single;

    await expectLater(
      service.build(group),
      throwsA(
        isA<CalibrationBacklogException>().having(
          (e) => e.message,
          'message',
          contains('No master bias at gain 76, offset 15, bin 1x1'),
        ),
      ),
    );
    expect(seam.flatCalls, isEmpty);
  });

  test(
    'a master flat built without settings reads them from its frames',
    () async {
      final flat = File('${tmp.path}/flat_L.fits');
      final flats = FlatLibraryService(
        dao: flatDao,
        seam: seam,
        readHeader: (path) async => FrameHeader({
          'FILTER': 'L',
          'GAIN': 76.0,
          'OFFSET': 15,
          'XBINNING': 1,
          'YBINNING': 1,
          'CCD-TEMP': -9.5,
        }),
      );

      final id = (await flats.buildMasterFlat(
        flatPaths: [flat.path, flat.path],
        outputPath: '${tmp.path}/master_flat.fits',
      )).libraryId;

      final entry = await flatDao.getEntryById(id);
      expect(entry!.filter, 'L');
      expect(entry.gain, 76);
      expect(entry.offset, 15);
      expect(entry.temperature, -9.5);
    },
  );

  test('a recorded wizard flat waits in the backlog', () async {
    await service.recordCapturedFlat(
      filePath: '${tmp.path}/Flats/L_1.fits',
      exposureSeconds: 2,
      capturedAt: night,
      filter: 'L',
      gain: 76,
      offset: 15,
    );
    await service.recordCapturedFlat(
      filePath: '${tmp.path}/Flats/L_2.fits',
      exposureSeconds: 2,
      capturedAt: night.add(const Duration(seconds: 5)),
      filter: 'L',
      gain: 76,
      offset: 15,
    );

    final group = (await service.pending()).single;

    expect(group.kind, CalibrationFrameKind.flat);
    expect(group.frames, hasLength(2));
  });

  test(
    'scheduled flats wait for bias then register once before integration',
    () async {
      await addFrames('flat', 20, start: night, exposure: 0.32, filter: 'Ha');
      await addFrames('light', 2, start: night, exposure: 180, filter: 'Ha');
      final lights = (await db.imagesDao.getAllImages())
          .where((f) => f.frameType == 'light')
          .toList();
      await service.scheduleFlat((await service.pending()).single, true);
      final container = ProviderContainer(
        overrides: [
          calibrationBacklogServiceProvider.overrideWithValue(service),
          calibrationBacklogProvider.overrideWith(
            (ref) => CalibrationBacklogNotifier(ref, remote: false),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(calibrationBacklogProvider.notifier);
      await expectLater(
        notifier.prepareForLights(lights),
        throwsA(isA<CalibrationBacklogException>()),
      );
      expect(seam.flatCalls, isEmpty);
      expect(await service.scheduledFlats(), isNotEmpty);
      await addMaster(frameType: 'bias', exposure: 0.001, createdAt: night);
      await notifier.prepareForLights(lights);
      expect(seam.flatCalls, hasLength(1));
      expect((await flatDao.getAllEntries()).single.filter, 'Ha');
      await notifier.prepareForLights(lights);
      expect(seam.flatCalls, hasLength(1));
    },
  );

  test('the notifier builds in turn and bumps the library revision', () async {
    await addFrames('dark', 20, start: night);
    await addFrames('bias', 50, start: night, exposure: 0.001, dir: 'Bias');
    final container = ProviderContainer(
      overrides: [
        calibrationBacklogServiceProvider.overrideWithValue(service),
        calibrationBacklogProvider.overrideWith(
          (ref) => CalibrationBacklogNotifier(ref, remote: false),
        ),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(calibrationBacklogProvider.notifier);
    await notifier.refresh();
    expect(
      container.read(calibrationBacklogProvider).groups.value,
      hasLength(2),
    );

    notifier.buildAll();
    // Bias is queued first so flats built later can use it.
    expect(
      container
          .read(calibrationBacklogProvider)
          .builds
          .values
          .map((b) => b.phase),
      everyElement(
        anyOf(CalibrationBuildPhase.queued, CalibrationBuildPhase.building),
      ),
    );
    while (container
        .read(calibrationBacklogProvider)
        .builds
        .values
        .any((b) => b.phase != CalibrationBuildPhase.built)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(masterCalls.map((c) => c.kind), ['bias', 'dark']);
    expect(container.read(calibrationLibraryRevisionProvider), 2);
    // The list is read again after the last build; wait for that read.
    for (
      var i = 0;
      i < 200 &&
          (container
                  .read(calibrationBacklogProvider)
                  .groups
                  .value
                  ?.isNotEmpty ??
              true);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(container.read(calibrationBacklogProvider).groups.value, isEmpty);
  });
}
