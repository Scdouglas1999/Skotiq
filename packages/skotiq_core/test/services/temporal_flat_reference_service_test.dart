import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/models/calibration/flat_reference.dart';
import 'package:skotiq_core/src/services/calibration_backlog_service.dart';
import 'package:skotiq_core/src/services/calibration_library_service.dart';
import 'package:skotiq_core/src/services/frame_header.dart';
import 'package:skotiq_core/src/services/temporal_flat_reference_service.dart';

class _Backlog extends Fake implements CalibrationBacklogService {
  final groups = <CalibrationBacklogGroup>[];
  var builds = 0;
  late String output;

  @override
  Future<Set<String>> dismissedKeys() async => {};
  @override
  Future<List<CalibrationBacklogGroup>> groupFrames(
    List<DbCapturedImage> frames, {
    double? toleranceC,
  }) async => groups;
  @override
  Future<CalibrationBacklogBuild> build(CalibrationBacklogGroup group) async {
    builds++;
    await File(output).writeAsString('built');
    return CalibrationBacklogBuild(
      kind: CalibrationFrameKind.flat,
      libraryId: 1,
      outputPath: output,
      framesCaptured: group.frames.length,
      framesCombined: group.frames.length,
    );
  }
}

void main() {
  late Directory dir;
  late SkotiqDatabase db;
  late TemporalFlatReferenceService resolver;
  late _Backlog backlog;
  final headers = <String, FrameHeader>{};
  const geometry = {
    'NAXIS1': 48,
    'NAXIS2': 36,
    'FILTER': 'B',
    'INSTRUME': 'Camera A',
    'GAIN': 76,
  };
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('temporal_reference');
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    headers.clear();
    backlog = _Backlog();
    resolver = TemporalFlatReferenceService(
      db,
      CalibrationLibraryService(
        db: db,
        flatLibraryDao: db.flatLibraryDao,
        tagsDao: db.calibrationTagsDao,
      ),
      backlog,
      readHeader: (path) async => headers[path]!,
    );
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<String> flat(
    String name,
    String date, {
    Map<String, Object> overrides = const {},
  }) async {
    final f = await File('${dir.path}/$name').create();
    headers[f.path] = FrameHeader({
      ...geometry,
      'DATE-OBS': date,
      ...overrides,
    });
    await db.flatLibraryDao.addEntry(filePath: f.path, filter: 'B', gain: 76);
    return f.path;
  }

  test(
    'matches the observation date on both sides, through the filter, camera, mode and detector footprint',
    () async {
      await flat('old', '2026-01-02');
      final nearby = await flat('later', '2026-10-30');
      await flat('newest', '2026-12-28');
      await flat(
        'other-camera',
        '2026-10-28',
        overrides: {'INSTRUME': 'Camera B'},
      );
      await flat('other-filter', '2026-10-28', overrides: {'FILTER': 'R'});
      await flat('other-mode', '2026-10-28', overrides: {'READOUTM': 'Fast'});
      await flat('other-roi', '2026-10-28', overrides: {'XORGSUBF': 4});
      await flat('other-size', '2026-10-28', overrides: {'NAXIS1': 50});
      final light = '${dir.path}/light.fits';
      headers[light] = FrameHeader({
        ...geometry,
        'READOUTM': 'Slow',
        'DATE-OBS': '2026-10-28T02:00:00',
      });
      expect(await resolver.findForLight(light), nearby);
      headers[light] = FrameHeader({
        ...geometry,
        'DATE-OBS': '2026-10-28',
        'FLATFILE': nearby,
      });
      expect(await resolver.findForLight(light), nearby);
      headers[light] = FrameHeader({
        ...geometry,
        'DATE-OBS': '2026-10-28',
        'FLATFILE': 'unknown.fits',
      });
      expect(await resolver.findForLight(light), isNull);
      expect(
        await resolver.findForCapture(width: 48, height: 36, filter: 'Ha'),
        isNull,
      );
    },
  );

  test(
    'raw lights require an exposure-, camera-, temperature- and detector-matched master dark',
    () async {
      final file = await File('${dir.path}/master-dark.fits').create();
      final cards = <String, Object>{
        ...geometry,
        'IMAGETYP': 'Master Dark',
        'EXPTIME': 120,
        'OFFSET': 15,
        'CCD-TEMP': -10,
        'XBINNING': 1,
        'YBINNING': 1,
      };
      headers[file.path] = FrameHeader(cards);
      await db.darkLibraryDao.addEntry(
        DarkLibraryCompanion.insert(
          filePath: file.path,
          exposureTime: 120,
          gain: const Value(76),
          offset: const Value(15),
          temperature: const Value(-10),
          masterDarkPath: Value(file.path),
          masterFrameCount: const Value(20),
        ),
      );
      final light = '${dir.path}/light.fits';
      headers[light] = FrameHeader({...cards, 'IMAGETYP': 'Light'});
      expect(await resolver.findDarkForLight(light), file.path);
      for (final mismatch in <Map<String, Object>>[
        {'EXPTIME': 90},
        {'CCD-TEMP': -2},
        {'GAIN': 77},
        {'OFFSET': 20},
        {'XBINNING': 2},
        {'NAXIS1': 44},
        {'XORGSUBF': 12},
        {'INSTRUME': 'Camera B'},
        {'DARKFILE': 'prior.fits'},
        {'CALSTAT': 'BDF'},
        {'BIASFILE': 'bias.fits'},
        {'FLATFILE': 'flat.fits'},
      ]) {
        headers[light] = FrameHeader({
          ...cards,
          'IMAGETYP': 'Light',
          ...mismatch,
        });
        expect(
          await resolver.findDarkForLight(light),
          isNull,
          reason: '$mismatch',
        );
      }
      headers[light] = FrameHeader({...cards}..remove('INSTRUME'));
      expect(await resolver.findDarkForLight(light), isNull);
    },
  );

  test('overlapping requests combine the closest raw set once', () async {
    await flat('old', '2026-01-01');
    final frames = <DbCapturedImage>[];
    for (var i = 0; i < 3; i++) {
      final f = await File('${dir.path}/flat$i').create();
      headers[f.path] = FrameHeader(geometry);
      await db
          .into(db.capturedImages)
          .insert(
            CapturedImagesCompanion.insert(
              filePath: f.path,
              fileName: 'flat$i',
              exposureDuration: 1,
              capturedAt: DateTime.utc(2026, 10, 29, 0, i),
            ),
          );
      frames.add((await db.imagesDao.getLatestImageByFilePath(f.path))!);
    }
    backlog.groups.add(
      CalibrationBacklogGroup(
        kind: CalibrationFrameKind.flat,
        night: '2026-10-28',
        frames: frames,
        exposureSeconds: 1,
        gain: 76,
        offset: null,
        binX: 1,
        binY: 1,
        filter: 'B',
        temperature: null,
        missingFiles: 0,
      ),
    );
    backlog.output = '${dir.path}/master.fits';
    Future<String?> resolve() => resolver.findForCapture(
      width: 48,
      height: 36,
      filter: 'B',
      gain: 76,
      camera: 'Camera A',
      capturedAt: DateTime.utc(2026, 10, 30),
    );
    expect(await Future.wait([resolve(), resolve()]), [
      backlog.output,
      backlog.output,
    ]);
    expect(backlog.builds, 1);
  });

  // A master built tonight from flats taken 2026-11-08 corrects a light
  // taken 2026-12-17 03:28 UTC. The age that matters is the flats', 38 days,
  // not the master's.
  group('the flat a light is matched with says when the flats were taken', () {
    const light = {...geometry, 'DATE-OBS': '2026-12-17T03:28:07'};

    test('a master built tonight from raw flats of 2026-11-08', () async {
      final frames = <DbCapturedImage>[];
      for (var i = 0; i < 3; i++) {
        final f = await File('${dir.path}/flat$i').create();
        headers[f.path] = FrameHeader(geometry);
        await db
            .into(db.capturedImages)
            .insert(
              CapturedImagesCompanion.insert(
                filePath: f.path,
                fileName: 'flat$i',
                exposureDuration: 1,
                capturedAt: DateTime.utc(2026, 11, 8, 23, 10 + i),
              ),
            );
        frames.add((await db.imagesDao.getLatestImageByFilePath(f.path))!);
      }
      backlog.groups.add(
        CalibrationBacklogGroup(
          kind: CalibrationFrameKind.flat,
          night: '2026-11-08',
          frames: frames,
          exposureSeconds: 1,
          gain: 76,
          offset: null,
          binX: 1,
          binY: 1,
          filter: 'B',
          temperature: null,
          missingFiles: 0,
        ),
      );
      backlog.output =
          '${dir.path}/MasterFlat_B_g76_o15_m10C_bin1_20261216-222918.fits';
      final lightPath = '${dir.path}/M42_B_0001.fits';
      headers[lightPath] = FrameHeader(light);

      final reference = await resolver.referenceForLight(lightPath);

      expect(reference, isNotNull);
      expect(reference!.path, backlog.output);
      expect(reference.takenFrom, DateTime.utc(2026, 11, 8, 23, 10));
      expect(reference.takenTo, DateTime.utc(2026, 11, 8, 23, 12));
      expect(reference.lightTakenAt, DateTime.utc(2026, 12, 17, 3, 28, 7));
      expect(reference.ageAtLight!.inDays, 38);
      expect(await resolver.findForLight(lightPath), backlog.output);
    });

    test('the same master once it is in the library', () async {
      final master = await flat('MasterFlat_B.fits', '2026-11-08T23:10:00');
      final lightPath = '${dir.path}/M42_B_0001.fits';
      headers[lightPath] = FrameHeader(light);

      final reference = await resolver.referenceForLight(lightPath);

      expect(reference?.path, master);
      expect(reference!.takenTo, DateTime.utc(2026, 11, 8, 23, 10));
      expect(reference.ageAtLight!.inDays, 38);
      final captured = await resolver.referenceForCapture(
        width: 48,
        height: 36,
        filter: 'B',
        gain: 76,
        camera: 'Camera A',
        capturedAt: DateTime.utc(2026, 12, 17, 3, 28, 7),
      );
      expect(captured, reference);
    });

    test('travels as JSON', () {
      final reference = FlatReference(
        path: r'C:\Flats\2026-11-08\B\MasterFlat_B.fits',
        takenFrom: DateTime.utc(2026, 11, 8, 23, 10),
        takenTo: DateTime.utc(2026, 11, 8, 23, 12),
        lightTakenAt: DateTime.utc(2026, 12, 17, 3, 28, 7),
      );
      expect(FlatReference.fromJson(reference.toJson()), reference);
      expect(reference.fileName, 'MasterFlat_B.fits');
      expect(FlatReference.fromJson({'path': 'x'}), isNull);
    });
  });
}
