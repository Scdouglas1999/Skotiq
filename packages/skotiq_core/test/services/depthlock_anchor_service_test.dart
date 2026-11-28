// The imaging host anchors a region marked on one of its frames from its own
// record of the frame: the header's TAN solution first, else the plate solve
// recorded on the frame's row. A client names only the frame and the boxes.

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../mocks/mock_backend.dart'
    show depthLockDefinitionFixture, depthLockGoalFixture;

class _MockDepthLockBackend extends Mock implements DepthLockBackend {}

class _MockCalibrationLibrary extends Mock implements CalibrationLibrary {}

const _structure = DepthLockPixelRect(x0: 100, y0: 100, x1: 900, y1: 700);
const _background = DepthLockPixelRect(x0: 1000, y0: 100, x1: 1400, y1: 400);

PlateSolveResult _solve({bool success = true}) => PlateSolveResult(
  success: success,
  ra: success ? 83.82 : 0,
  dec: success ? -5.39 : 0,
  rotation: 0,
  pixelScale: success ? 0.72 : 0,
  fieldWidth: 0.8,
  fieldHeight: 0.6,
  solveTimeSecs: 2,
  error: success ? null : 'The solver found no solution.',
  cd11: 0,
  cd12: 0,
  cd21: 0,
  cd22: 0,
  sipAOrder: 0,
  sipBOrder: 0,
  sipACoeffs: Float64List(0),
  sipBCoeffs: Float64List(0),
  sipApOrder: 0,
  sipBpOrder: 0,
  sipApCoeffs: Float64List(0),
  sipBpCoeffs: Float64List(0),
);

final DateTime _liveFrameAt = DateTime.utc(2026, 11, 28, 4, 12, 9, 431);

DepthLockReferenceInfo _info({
  ReferenceGeometry? geometry,
  bool monochrome = true,
  int width = 4144,
  int height = 2822,
}) => DepthLockReferenceInfo(
  width: width,
  height: height,
  pixelType: 'u16',
  monochrome: monochrome,
  geometry: geometry,
  geometryIssue: geometry == null
      ? 'DepthLock requires a celestial TAN reference'
      : null,
  pixelScaleArcsec: geometry == null ? null : 0.72,
  acquisition: depthLockDefinitionFixture().acquisition,
);

int _apertures(DepthLockMeasurement measurement) =>
    (measurement.region.widthArcsec / measurement.scaleArcsec).floor() *
    (measurement.region.heightArcsec / measurement.scaleArcsec).floor();

void main() {
  late SkotiqDatabase db;
  late _MockDepthLockBackend backend;
  late _MockCalibrationLibrary library;
  late ProviderContainer container;
  final referenced = <ReferenceGeometry>[];
  final solved = <String>[];
  late PlateSolveResult? solveAnswer;
  late Directory referencesFolder;

  setUpAll(() {
    registerFallbackValue(depthLockDefinitionFixture().reference);
    registerFallbackValue(
      const LightFrameContext(gain: null, offset: null, exposureSeconds: 1),
    );
  });

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    backend = _MockDepthLockBackend();
    library = _MockCalibrationLibrary();
    referenced.clear();
    solved.clear();
    solveAnswer = _solve();
    final refsRoot = Directory.systemTemp.createTempSync('depthlock_refs_');
    addTearDown(() => refsRoot.delete(recursive: true));
    referencesFolder = Directory('${refsRoot.path}/depthlock_references');
    when(() => backend.listDepthLockGoals()).thenAnswer((_) async => []);
    when(
      () => backend.depthLockSkyRectangle(
        reference: any(named: 'reference'),
        x0: any(named: 'x0'),
        y0: any(named: 'y0'),
        x1: any(named: 'x1'),
        y1: any(named: 'y1'),
      ),
    ).thenAnswer((invocation) async {
      referenced.add(
        invocation.namedArguments[#reference] as ReferenceGeometry,
      );
      return depthLockDefinitionFixture().measurement.region;
    });
    when(() => library.match(any())).thenAnswer(
      (invocation) async => CalibrationMatchSet(
        context: invocation.positionalArguments.first as LightFrameContext,
        dark: CalibrationMatch(
          record: CalibrationMasterRecord(
            type: CalibrationMasterType.dark,
            id: 7,
            filePath: '/host/masters/dark_300s.fits',
            isMaster: true,
            createdAt: DateTime.utc(2026, 11, 1),
          ),
          score: 1,
        ),
      ),
    );
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        depthLockBackendProvider.overrideWithValue(backend),
        calibrationLibraryProvider.overrideWithValue(library),
        activeProfileProvider.overrideWith((ref) => Stream.value(null)),
        depthLockFrameSolverProvider.overrideWithValue((path) async {
          solved.add(path);
          return solveAnswer;
        }),
        depthLockReferencesFolderProvider.overrideWithValue(
          () async => referencesFolder,
        ),
        depthLockFrameStartReaderProvider.overrideWithValue(
          // Every live-view file here, and every copy of one, holds the
          // frame captured at _liveFrameAt.
          (path) async => path.contains('liveview_') ? _liveFrameAt : null,
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  });

  Future<int> insertFrame(String path, {int? targetId}) =>
      db.imagesDao.insertSequenceFrame(
        filePath: path,
        fileName: path.split('/').last,
        fileFormat: 'fits',
        exposureDuration: 300,
        capturedAt: DateTime.utc(2026, 11, 27, 4),
        isAccepted: true,
        producingNodeId: 'lights',
        targetId: targetId,
      );

  Future<DepthLockAnchoredGoal> anchor(
    String path, {
    int? capturedImageId,
    int? drawnOnWidth,
    int? drawnOnHeight,
    DateTime? frameCapturedAt,
  }) => container
      .read(depthLockAnchorProvider)
      .anchor(
        DepthLockAnchorRequest(
          framePath: path,
          capturedImageId: capturedImageId,
          structure: _structure,
          background: _background,
          drawnOnWidth: drawnOnWidth,
          drawnOnHeight: drawnOnHeight,
          frameCapturedAt: frameCapturedAt,
          projectId: 'project-9',
        ),
      );

  test(
    'the header solution anchors the region, with the library masters',
    () async {
      final header = depthLockDefinitionFixture().reference;
      when(
        () => backend.inspectDepthLockReference('/host/lights/m42_0001.fits'),
      ).thenAnswer((_) async => _info(geometry: header));

      final anchored = await anchor(
        '/host/lights/m42_0001.fits',
        drawnOnWidth: 4144,
        drawnOnHeight: 2822,
      );

      final definition = anchored.definition;
      expect(definition.reference, header);
      expect(referenced, [header, header]);
      expect(definition.referencePath, '/host/lights/m42_0001.fits');
      expect(definition.label, 'm42_0001');
      expect(definition.projectId, 'project-9');
      expect(definition.filterName, 'Ha');
      expect(definition.darkPath, '/host/masters/dark_300s.fits');
      expect(definition.flatPath, '');
      expect(definition.measurement.threshold, kDepthLockSeedThreshold);
      expect(_apertures(definition.measurement), inInclusiveRange(16, 256));
      expect(definition.automaticCompletion, isFalse);
      expect(anchored.masters?.dark?.record.id, 7);
      expect(anchored.capturedImageId, isNull);
    },
  );

  test('a frame with no header solution anchors on the solve recorded on its '
      'row', () async {
    const path = '/host/PhoneCaptures/snapshot_0003.fits';
    final targetId = await db
        .into(db.targets)
        .insert(TargetsCompanion.insert(name: 'M42', ra: 5.6, dec: -5.4));
    final id = await insertFrame(path, targetId: targetId);
    await db.imagesDao.updatePlateSolveResult(
      id,
      solvedRa: 83.82 / 15,
      solvedDec: -5.39,
      solvedRotation: 0,
      solvedPixelScale: 0.72,
    );
    when(
      () => backend.inspectDepthLockReference(path),
    ).thenAnswer((_) async => _info());

    final anchored = await anchor(path);

    final reference = anchored.definition.reference;
    expect(reference.crval1, closeTo(83.82, 1e-9));
    expect(reference.crval2, closeTo(-5.39, 1e-9));
    expect(reference.width, 4144);
    expect(reference.pixelScaleArcsec, closeTo(0.72, 1e-6));
    expect(anchored.capturedImageId, id);
    expect(anchored.definition.targetId, '$targetId');
  });

  test('a frame named by its row id anchors on that row', () async {
    final id = await insertFrame('/host/lights/C_0001.fits');
    await db.imagesDao.updatePlateSolveResult(
      id,
      solvedRa: 1,
      solvedDec: 20,
      solvedRotation: 0,
      solvedPixelScale: 1.1,
    );
    when(
      () => backend.inspectDepthLockReference(any()),
    ).thenAnswer((_) async => _info());

    // The client's path spells the folder differently from the row's.
    final anchored = await anchor(
      r'\host\lights\C_0001.fits',
      capturedImageId: id,
    );

    expect(anchored.capturedImageId, id);
    expect(anchored.definition.reference.crval1, closeTo(15, 1e-9));
  });

  test('a region drawn on another grid is refused before anything is '
      'anchored', () async {
    when(() => backend.inspectDepthLockReference(any())).thenAnswer(
      (_) async => _info(geometry: depthLockDefinitionFixture().reference),
    );
    await expectLater(
      anchor('/host/lights/a.fits', drawnOnWidth: 2072, drawnOnHeight: 1411),
      throwsA(
        isA<DepthLockAnchorRefusal>().having(
          (r) => r.message,
          'message',
          contains('2072 × 1411'),
        ),
      ),
    );
    expect(referenced, isEmpty);
  });

  test('a color frame cannot anchor a goal', () async {
    when(() => backend.inspectDepthLockReference(any())).thenAnswer(
      (_) async => _info(
        geometry: depthLockDefinitionFixture().reference,
        monochrome: false,
      ),
    );
    await expectLater(
      anchor('/host/lights/osc.fits'),
      throwsA(isA<DepthLockAnchorRefusal>()),
    );
  });

  test(
    'a library that cannot answer leaves the masters to the editor',
    () async {
      when(() => backend.inspectDepthLockReference(any())).thenAnswer(
        (_) async => _info(geometry: depthLockDefinitionFixture().reference),
      );
      when(
        () => library.match(any()),
      ).thenThrow(StateError('the library database is locked'));

      final anchored = await anchor('/host/lights/a.fits');

      expect(anchored.masters, isNull);
      expect(anchored.mastersIssue, contains('the library database is locked'));
      expect(anchored.definition.darkPath, '');
    },
  );

  test('the answer survives the wire unchanged', () async {
    when(() => backend.inspectDepthLockReference(any())).thenAnswer(
      (_) async => _info(geometry: depthLockDefinitionFixture().reference),
    );
    final anchored = await anchor('/host/lights/a.fits');
    final decoded = DepthLockAnchoredGoal.fromJson(anchored.toJson());
    expect(decoded.definition.toJson(), anchored.definition.toJson());
    expect(
      decoded.masters?.dark?.record.filePath,
      '/host/masters/dark_300s.fits',
    );
  });

  test('a saved frame nobody solved is solved on the host and anchors on '
      'that solve', () async {
    const path = '/host/PhoneCaptures/snapshot_0004.fits';
    final id = await insertFrame(path);
    when(
      () => backend.inspectDepthLockReference(path),
    ).thenAnswer((_) async => _info());

    final anchored = await anchor(path);

    expect(solved, [path]);
    expect(anchored.capturedImageId, id);
    expect(anchored.definition.reference.crval1, closeTo(83.82, 1e-9));
    expect(anchored.definition.reference.crval2, closeTo(-5.39, 1e-9));
    expect(anchored.definition.reference.pixelScaleArcsec, closeTo(0.72, 1e-6));
  });

  test('a scratch frame with no row is solved on the host too', () async {
    const path = '/host/data/scratch_frames/capture_1795752000000.fits';
    when(
      () => backend.inspectDepthLockReference(path),
    ).thenAnswer((_) async => _info());

    final anchored = await anchor(path);

    expect(solved, [path]);
    expect(anchored.capturedImageId, isNull);
    expect(anchored.definition.reference.crval1, closeTo(83.82, 1e-9));
  });

  test('a frame the host cannot solve says why', () async {
    solveAnswer = _solve(success: false);
    when(
      () => backend.inspectDepthLockReference(any()),
    ).thenAnswer((_) async => _info());

    await expectLater(
      anchor('/host/data/scratch_frames/capture_1.fits'),
      throwsA(
        isA<DepthLockAnchorRefusal>().having(
          (r) => r.message,
          'message',
          allOf(
            contains('capture_1.fits'),
            contains('The solver found no solution.'),
          ),
        ),
      ),
    );
  });

  test('a solved row is not solved again', () async {
    const path = '/host/lights/solved.fits';
    final id = await insertFrame(path);
    await db.imagesDao.updatePlateSolveResult(
      id,
      solvedRa: 1,
      solvedDec: 20,
      solvedRotation: 0,
      solvedPixelScale: 1.1,
    );
    when(
      () => backend.inspectDepthLockReference(path),
    ).thenAnswer((_) async => _info());
    await anchor(path);
    expect(solved, isEmpty);
  });

  test('a refused live-view anchor leaves no copy behind', () async {
    final root = await Directory.systemTemp.createTemp('depthlock_anchor_');
    addTearDown(() => root.delete(recursive: true));
    final scratch = Directory('${root.path}/scratch_frames')..createSync();
    referencesFolder = Directory('${root.path}/depthlock_references');
    final live = File('${scratch.path}/liveview_sim_camera.fits')
      ..writeAsBytesSync([1, 2, 3, 4]);
    when(
      () => backend.inspectDepthLockReference(any()),
    ).thenAnswer((_) async => _info(monochrome: false));

    await expectLater(
      anchor(live.path, frameCapturedAt: _liveFrameAt),
      throwsA(isA<DepthLockAnchorRefusal>()),
    );

    final pinned = Directory('${root.path}/depthlock_references');
    expect(pinned.existsSync() ? pinned.listSync() : const [], isEmpty);
  });

  test('the reused live-view frame is copied before it is anchored', () async {
    final root = await Directory.systemTemp.createTemp('depthlock_anchor_');
    addTearDown(() => root.delete(recursive: true));
    final scratch = Directory('${root.path}/scratch_frames')..createSync();
    referencesFolder = Directory('${root.path}/depthlock_references');
    final live = File('${scratch.path}/liveview_sim_camera.fits')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final inspected = <String>[];
    when(() => backend.inspectDepthLockReference(any())).thenAnswer((
      invocation,
    ) async {
      inspected.add(invocation.positionalArguments.first as String);
      return _info();
    });

    final anchored = await anchor(live.path, frameCapturedAt: _liveFrameAt);

    final reference = anchored.definition.referencePath;
    expect(reference, isNot(live.path));
    expect(
      reference,
      startsWith('${root.path}/depthlock_references/liveview_sim_camera_'),
    );
    expect(File(reference).readAsBytesSync(), [1, 2, 3, 4]);
    // The copy is what was read and solved, so the frozen geometry and the
    // goal's reference path describe the same frame.
    expect(inspected, [reference]);
    expect(solved, [reference]);
    // Named for what was on screen, not the scratch file the live view
    // reuses for every frame.
    final marked = _liveFrameAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    expect(
      anchored.definition.label,
      '${anchored.definition.filterName} live view at '
      '${two(marked.hour)}:${two(marked.minute)}',
    );
  });

  group('the seed aperture scale', () {
    Future<DepthLockMeasurement> seedFor(double width, double height) async {
      when(
        () => backend.depthLockSkyRectangle(
          reference: any(named: 'reference'),
          x0: any(named: 'x0'),
          y0: any(named: 'y0'),
          x1: any(named: 'x1'),
          y1: any(named: 'y1'),
        ),
      ).thenAnswer(
        (_) async => SkyRectangle(
          raDeg: 202.5,
          decDeg: 47.2,
          widthArcsec: width,
          heightArcsec: height,
          rotationDeg: 0,
        ),
      );
      when(() => backend.inspectDepthLockReference(any())).thenAnswer(
        (_) async => _info(geometry: depthLockDefinitionFixture().reference),
      );
      return (await anchor(
        '/host/lights/m51_0001.fits',
      )).definition.measurement;
    }

    test('is the Faint preset when that grid fits the region', () async {
      final measurement = await seedFor(100, 80);
      expect(measurement.scaleArcsec, kDepthLockSeedScaleArcsec);
    });

    test('coarsens a box too big for 256 Faint apertures', () async {
      // 500 x 400 px drawn at 0.78"/px: 38 x 31 apertures of 10".
      final measurement = await seedFor(388, 310);
      expect(_apertures(measurement), inInclusiveRange(16, 256));
    });

    test('refines a box too small for 16 Faint apertures', () async {
      final measurement = await seedFor(30, 30);
      expect(_apertures(measurement), inInclusiveRange(16, 256));
    });
  });

  group('a live-view region names its frame', () {
    late Directory root;
    late File live;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('depthlock_anchor_');
      addTearDown(() => root.delete(recursive: true));
      final scratch = Directory('${root.path}/scratch_frames')..createSync();
      referencesFolder = Directory('${root.path}/depthlock_references');
      referencesFolder = Directory('${root.path}/depthlock_references');
      live = File('${scratch.path}/liveview_sim_camera.fits')
        ..writeAsBytesSync([1, 2, 3, 4]);
      when(
        () => backend.inspectDepthLockReference(any()),
      ).thenAnswer((_) async => _info());
    });

    List<FileSystemEntity> copies() {
      final pinned = Directory('${root.path}/depthlock_references');
      return pinned.existsSync() ? pinned.listSync() : const [];
    }

    test('and anchors on it while the host still holds it', () async {
      final anchored = await anchor(live.path, frameCapturedAt: _liveFrameAt);
      expect(anchored.definition.referencePath, isNot(live.path));
      expect(copies(), hasLength(1));
    });

    test('is refused once the live view has moved on', () async {
      await expectLater(
        anchor(
          live.path,
          frameCapturedAt: _liveFrameAt.subtract(const Duration(seconds: 5)),
        ),
        throwsA(
          isA<DepthLockAnchorRefusal>().having(
            (refusal) => refusal.message,
            'message',
            contains('no longer holds the live-view frame'),
          ),
        ),
      );
      expect(solved, isEmpty);
      expect(copies(), isEmpty);
    });

    test('is refused when it does not say which frame', () async {
      await expectLater(
        anchor(live.path),
        throwsA(isA<DepthLockAnchorRefusal>()),
      );
      expect(copies(), isEmpty);
    });
  });

  group('copies no goal names', () {
    File copy(String name, Duration age) {
      referencesFolder.createSync(recursive: true);
      final file = File('${referencesFolder.path}/$name')
        ..writeAsStringSync('x');
      file.setLastModifiedSync(DateTime.now().subtract(age));
      return file;
    }

    setUp(() {
      when(() => backend.inspectDepthLockReference(any())).thenAnswer(
        (_) async => _info(geometry: depthLockDefinitionFixture().reference),
      );
    });

    test('are swept by the next anchor once no editor can be open', () async {
      final abandoned = copy('liveview_cam_1.fits', const Duration(days: 2));
      final named = copy('liveview_cam_2.fits', const Duration(days: 2));
      final fresh = copy('liveview_cam_3.fits', const Duration(minutes: 1));
      when(() => backend.listDepthLockGoals()).thenAnswer(
        (_) async => [
          depthLockGoalFixture(
            definition: DepthLockGoalDefinition.fromJson({
              ...depthLockDefinitionFixture().toJson(),
              'referencePath': named.path,
            }),
          ),
        ],
      );

      await anchor('/host/lights/m51_0001.fits');

      expect(abandoned.existsSync(), isFalse);
      expect(named.existsSync(), isTrue);
      expect(fresh.existsSync(), isTrue);
    });

    test('stay when the goal store cannot say which goals exist', () async {
      final abandoned = copy('liveview_cam_1.fits', const Duration(days: 2));
      when(
        () => backend.listDepthLockGoals(),
      ).thenThrow(StateError('The DepthLock goal store is not open'));

      await expectLater(anchor('/host/lights/m51_0001.fits'), throwsStateError);
      expect(abandoned.existsSync(), isTrue);
    });
  });
}
