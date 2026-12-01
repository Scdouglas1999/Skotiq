// The local mosaic workflow: every design value reaches
// `MosaicProjectService.createProject` under the right name and unit, and the
// artifact layout persisted `integrated_masters` rows name stays fixed.

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

class _MockService extends Mock implements MosaicProjectService {}

/// Stub `createProject` (all args matched by `any`) to echo [returns] AND record
/// each call's named arguments as a `String → value` map.
List<Map<String, Object?>> _recordCreateCalls(
  _MockService service, {
  required int returns,
}) {
  final calls = <Map<String, Object?>>[];
  when(
    () => service.createProject(
      name: any(named: 'name'),
      rows: any(named: 'rows'),
      cols: any(named: 'cols'),
      centerRa: any(named: 'centerRa'),
      centerDec: any(named: 'centerDec'),
      targetId: any(named: 'targetId'),
      overlapPct: any(named: 'overlapPct'),
      positionAngleDeg: any(named: 'positionAngleDeg'),
      panelWidthArcmin: any(named: 'panelWidthArcmin'),
      panelHeightArcmin: any(named: 'panelHeightArcmin'),
      panelTargetId: any(named: 'panelTargetId'),
      startCorner: any(named: 'startCorner'),
      serpentine: any(named: 'serpentine'),
      disabledCells: any(named: 'disabledCells'),
    ),
  ).thenAnswer((invocation) async {
    calls.add({
      for (final entry in invocation.namedArguments.entries)
        _symbolName(entry.key): entry.value,
    });
    return returns;
  });
  return calls;
}

/// `Symbol("centerRa")` -> `"centerRa"`.
String _symbolName(Symbol symbol) {
  final s = symbol.toString(); // Symbol("centerRa")
  return s.substring('Symbol("'.length, s.length - 2);
}

void main() {
  late _MockService service;
  late SkotiqDatabase db;
  late LocalMosaicProjectWorkflow controller;

  setUpAll(() {
    registerFallbackValue(MosaicStartCorner.topLeft);
    registerFallbackValue(<({int row, int col})>{});
  });

  setUp(() {
    service = _MockService();
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    controller = LocalMosaicProjectWorkflow(
      service: service,
      projectsDao: MosaicProjectsDao(db),
      panelsDao: MosaicPanelsDao(db),
      mastersDao: IntegratedMastersDao(db),
      artifactsBaseDir: () async => '/data/skotiq_mosaic',
    );
  });

  tearDown(() => db.close());

  const design = MosaicProjectDesign(
    name: 'Mosaic 12.50h 30.0°',
    centerRaHours: 12.5,
    centerDecDegrees: 30.0,
    rows: 2,
    cols: 3,
    overlapPercent: 12.0,
    positionAngleDeg: 45.0,
    panelWidthArcmin: 60.0,
    panelHeightArcmin: 40.0,
    targetId: 7,
  );

  test('createProject forwards the design values to the service', () async {
    final calls = _recordCreateCalls(service, returns: 99);

    final id = await controller.createProject(design);

    expect(
      id,
      99,
      reason: 'returns the new mosaic_projects.id from the service',
    );
    expect(calls, hasLength(1), reason: 'exactly one create call');

    final args = calls.single;
    expect(args['name'], 'Mosaic 12.50h 30.0°');
    expect(args['rows'], 2); // vertical panel count
    expect(args['cols'], 3); // horizontal panel count
    expect(args['centerRa'], 12.5); // hours
    expect(args['centerDec'], 30.0); // degrees
    expect(args['targetId'], 7);
    expect(args['overlapPct'], 12.0);
    expect(args['positionAngleDeg'], 45.0);
    expect(args['panelWidthArcmin'], 60.0);
    expect(args['panelHeightArcmin'], 40.0);
    expect(args['startCorner'], MosaicStartCorner.topLeft);
    expect(args['serpentine'], isTrue);
  });

  test('a null design targetId is forwarded as null (ad-hoc center)', () async {
    final calls = _recordCreateCalls(service, returns: 1);

    const adHoc = MosaicProjectDesign(
      name: 'Mosaic 0.00h 0.0°',
      centerRaHours: 0,
      centerDecDegrees: 0,
      rows: 1,
      cols: 2,
      overlapPercent: 10,
      positionAngleDeg: 0,
      panelWidthArcmin: 30,
      panelHeightArcmin: 20,
    );

    await controller.createProject(adHoc);

    expect(calls.single['targetId'], isNull);
  });

  test('createProject forwards the design panel targets', () async {
    // A durable mosaic carries a distinct capture target per panel, so each
    // panel's frames stay its own.
    final calls = _recordCreateCalls(service, returns: 5);
    const panelToTarget = {0: 101, 1: 102, 2: 103, 3: 104, 4: 105, 5: 106};

    const design = MosaicProjectDesign(
      name: 'Mosaic 12.50h 30.0°',
      centerRaHours: 12.5,
      centerDecDegrees: 30.0,
      rows: 2,
      cols: 3,
      overlapPercent: 12.0,
      positionAngleDeg: 0.0,
      panelWidthArcmin: 60.0,
      panelHeightArcmin: 40.0,
      panelTargetIds: panelToTarget,
    );

    await controller.createProject(design);

    final forwarded = calls.single['panelTargetId'] as int? Function(int)?;
    expect(
      forwarded,
      isNotNull,
      reason: 'the per-panel target callback must reach the service',
    );
    // Each panel index resolves to its OWN distinct target id.
    expect(forwarded!(0), 101);
    expect(forwarded(3), 104);
    expect(forwarded(5), 106);
    // The six panels map to six DISTINCT capture targets (no pooling).
    final ids = {for (var i = 0; i < 6; i++) forwarded(i)};
    expect(ids, hasLength(6));
  });

  test('a design without panel targets forwards none', () async {
    final calls = _recordCreateCalls(service, returns: 2);

    await controller.createProject(design);

    expect(
      calls.single['panelTargetId'],
      isNull,
      reason: 'ad-hoc designs leave per-panel targets to the service',
    );
  });

  group('artifact layout', () {
    test('a panel master is <base>/project_<id>/panel_<index>.fits', () {
      const panel = MosaicProjectPanel(
        projectId: 3,
        panelIndex: 2,
        centerRa: 1,
        centerDec: 2,
      );
      expect(
        MosaicArtifactPaths.panelMaster('/data/skotiq_mosaic', panel),
        '/data/skotiq_mosaic/project_3/panel_2.fits',
      );
    });

    test('a stitched mosaic lands in <base>/project_<id>', () {
      final project = MosaicProject(
        id: 3,
        name: 'Veil',
        rows: 1,
        cols: 2,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );
      expect(
        MosaicArtifactPaths.stitchDirectory('/data/skotiq_mosaic', project),
        '/data/skotiq_mosaic/project_3',
      );
    });
  });
}
