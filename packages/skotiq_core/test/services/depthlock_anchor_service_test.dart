// The imaging host anchors a region marked on one of its frames from its own
// record of the frame: the header's TAN solution first, else the plate solve
// recorded on the frame's row. A client names only the frame and the boxes.

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../mocks/mock_backend.dart' show depthLockDefinitionFixture;

class _MockDepthLockBackend extends Mock implements DepthLockBackend {}

class _MockCalibrationLibrary extends Mock implements CalibrationLibrary {}

const _structure = DepthLockPixelRect(x0: 100, y0: 100, x1: 900, y1: 700);
const _background = DepthLockPixelRect(x0: 1000, y0: 100, x1: 1400, y1: 400);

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

void main() {
  late SkotiqDatabase db;
  late _MockDepthLockBackend backend;
  late _MockCalibrationLibrary library;
  late ProviderContainer container;
  final referenced = <ReferenceGeometry>[];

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
      expect(definition.measurement.scaleArcsec, kDepthLockSeedScaleArcsec);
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
}
