// A linked client works on the host's mosaic projects through
// `/api/mosaic/projects`: what it reads is the host's project with each master
// joined to its panel by id, the masters' previews are local copies, and a
// design reaches the host whole.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

class _MockHost extends Mock implements HostMosaics {}

final _created = DateTime.utc(2026, 11, 30, 21);
final _updated = DateTime.utc(2026, 12, 1, 4, 30);

MosaicProject _project() => MosaicProject(
  id: 7,
  targetId: 3,
  name: 'Veil',
  rows: 1,
  cols: 2,
  overlapPct: 15,
  positionAngleDeg: 12.5,
  startCorner: MosaicStartCorner.bottomRight,
  serpentine: false,
  status: MosaicProjectStatus.complete,
  outputMasterId: 90,
  createdAt: _created,
  updatedAt: _updated,
  hubMosaicId: 'hub-1',
  collabRole: 'owner',
  collabStatus: 'open',
);

MosaicProjectPanel _panel(int index, int? masterId) => MosaicProjectPanel(
  id: 100 + index,
  projectId: 7,
  panelIndex: index,
  centerRa: 20.8 + index / 10,
  centerDec: 31.2,
  targetId: 40 + index,
  integratedMasterId: masterId,
  capturedCount: 12,
  status: masterId == null
      ? MosaicPanelStatus.capturing
      : MosaicPanelStatus.integrated,
);

IntegratedMaster _master(int id, {String? preview}) => IntegratedMaster(
  id: id,
  targetId: 41,
  name: 'panel master $id',
  masterFitsPath: '/host/skotiq_mosaic/project_7/panel_$id.fits',
  previewPngPath: preview,
  sidecarPath: null,
  rejectionMapPath: null,
  rejectionMapPreviewPath: '/host/reject_$id.png',
  coverageMapPreviewPath: '/host/coverage_$id.png',
  status: IntegratedMasterStatus.finalized,
  accumulationMode: AccumulationMode.batch,
  channels: 3,
  width: 4144,
  height: 2822,
  frameCount: 12,
  totalIntegrationSeconds: 3600,
  filter: 'L',
  settingsJson: '{}',
  statsJson: '{}',
  createdAt: _created,
  updatedAt: _updated,
  wcsCrval1: 312.5,
  wcsCrval2: 31.2,
);

void main() {
  late _MockHost host;
  late Directory cache;
  late LinkedMosaicProjectWorkflow workflow;

  setUp(() {
    host = _MockHost();
    cache = Directory.systemTemp.createTempSync('linked_mosaic_');
    workflow = LinkedMosaicProjectWorkflow(
      host: host,
      hostIdentity: 'http://host.local:8080|',
      previewCacheDir: () async => cache.path,
    );
  });

  tearDown(() => cache.deleteSync(recursive: true));

  test(
    'a project reads back with each master joined to its panel by id',
    () async {
      // The panel master is listed AFTER a master no panel names, so a join by
      // position would hand panel 1 the wrong master.
      final snapshot = MosaicProjectSnapshot(
        project: _project(),
        panels: [_panel(0, null), _panel(1, 55)],
        panelMasters: {
          56: _master(56),
          55: _master(55, preview: '/host/panel_55.png'),
        },
        stitchedMaster: _master(90, preview: '/host/mosaic.png'),
      );
      when(
        () => host.mosaicGetProject(7),
      ).thenAnswer((_) async => MosaicProjectWire.snapshot(snapshot));
      when(
        () => host.mosaicMasterPreview(7, 55),
      ).thenAnswer((_) async => Uint8List.fromList([1, 2, 3]));
      when(
        () => host.mosaicMasterPreview(7, 90),
      ).thenAnswer((_) async => Uint8List.fromList([9]));

      final read = await workflow.load(7);

      final project = read.project!;
      expect(project.startCorner, MosaicStartCorner.bottomRight);
      expect(project.serpentine, isFalse);
      expect(project.collabMosaicStatus, CollabMosaicStatus.open);
      expect(project.updatedAt.toUtc(), _updated);
      expect([for (final p in read.panels) p.integratedMasterId], [null, 55]);
      final panelMaster = read.panelMasters[read.panels[1].integratedMasterId]!;
      expect(panelMaster.name, 'panel master 55');
      expect(panelMaster.wcsCrval1, 312.5);
      expect(
        File(panelMaster.previewPngPath!).readAsBytesSync(),
        [1, 2, 3],
        reason: 'the preview is drawn from a local copy of the host file',
      );
      expect(panelMaster.rejectionMapPreviewPath, isNull);
      expect(panelMaster.coverageMapPreviewPath, isNull);
      expect(read.panelMasters[56]!.previewPngPath, isNull);
      expect(File(read.stitchedMaster!.previewPngPath!).readAsBytesSync(), [9]);

      // A master that has not changed is not fetched again.
      await workflow.load(7);
      verify(() => host.mosaicMasterPreview(7, 55)).called(1);
    },
  );

  test(
    'a preview the host cannot send leaves only that master without one',
    () async {
      final snapshot = MosaicProjectSnapshot(
        project: _project(),
        panels: [_panel(0, 55), _panel(1, 56)],
        panelMasters: {
          55: _master(55, preview: '/host/gone.png'),
          56: _master(56, preview: '/host/panel_56.png'),
        },
      );
      when(
        () => host.mosaicGetProject(7),
      ).thenAnswer((_) async => MosaicProjectWire.snapshot(snapshot));
      when(
        () => host.mosaicMasterPreview(7, 55),
      ).thenThrow(Exception('404 mosaic_preview_not_found'));
      when(
        () => host.mosaicMasterPreview(7, 56),
      ).thenAnswer((_) async => Uint8List.fromList([5]));

      final read = await workflow.load(7);

      expect(read.project, isNotNull);
      expect(read.panelMasters[55]!.previewPngPath, isNull);
      expect(File(read.panelMasters[56]!.previewPngPath!).readAsBytesSync(), [
        5,
      ]);
    },
  );

  test('a project the host does not have reads as no project', () async {
    when(() => host.mosaicGetProject(8)).thenAnswer((_) async => null);
    expect((await workflow.load(8)).project, isNull);
  });

  test('a design reaches the host whole', () async {
    Map<String, dynamic>? sent;
    when(() => host.mosaicCreateProject(any())).thenAnswer((invocation) async {
      sent = invocation.positionalArguments.single as Map<String, dynamic>;
      return 12;
    });
    const design = MosaicProjectDesign(
      name: 'Veil',
      centerRaHours: 20.85,
      centerDecDegrees: 31.2,
      rows: 2,
      cols: 3,
      overlapPercent: 20,
      positionAngleDeg: 33,
      panelWidthArcmin: 75.5,
      panelHeightArcmin: 50.25,
      startCorner: MosaicStartCorner.topRight,
      serpentine: false,
      disabledCells: {(row: 1, col: 2)},
      targetId: 3,
      panelTargetIds: {0: 41, 4: 45},
    );

    expect(await workflow.createProject(design), 12);

    final back = MosaicProjectWire.designFrom(sent!);
    expect(back.name, 'Veil');
    expect(back.centerRaHours, 20.85);
    expect(back.centerDecDegrees, 31.2);
    expect((back.rows, back.cols), (2, 3));
    expect(back.overlapPercent, 20);
    expect(back.positionAngleDeg, 33);
    expect((back.panelWidthArcmin, back.panelHeightArcmin), (75.5, 50.25));
    expect(back.startCorner, MosaicStartCorner.topRight);
    expect(back.serpentine, isFalse);
    expect(back.disabledCells, {(row: 1, col: 2)});
    expect(back.targetId, 3);
    expect(back.panelTargetIds, {0: 41, 4: 45});
  });

  test('capture launches from the host targets, then marks the host', () async {
    final request = MosaicCaptureRequest(
      project: _project(),
      panels: [_panel(0, null), _panel(1, 55)],
      panelTargetIds: {0: 40, 1: 41},
    );
    when(
      () => host.mosaicCaptureRequest(7),
    ).thenAnswer((_) async => MosaicProjectWire.captureRequest(request));
    when(() => host.mosaicMarkCapturing(7)).thenAnswer((_) async {});

    MosaicCaptureRequest? launched;
    await workflow.startCapture(7, launcher: (r) async => launched = r);

    expect(launched!.panelTargetIds, {0: 40, 1: 41});
    expect([for (final p in launched!.panels) p.id], [100, 101]);
    verify(() => host.mosaicMarkCapturing(7)).called(1);
  });

  test('a launcher that refuses leaves the host project as it was', () async {
    when(() => host.mosaicCaptureRequest(7)).thenAnswer(
      (_) async => MosaicProjectWire.captureRequest(
        MosaicCaptureRequest(
          project: _project(),
          panels: [_panel(0, null)],
          panelTargetIds: {0: 40},
        ),
      ),
    );

    await expectLater(
      workflow.startCapture(
        7,
        launcher: (_) async => throw StateError('no FOV'),
      ),
      throwsStateError,
    );
    verifyNever(() => host.mosaicMarkCapturing(any()));
  });

  test('integration outcomes come back from the host job', () async {
    when(() => host.mosaicIntegrate(7, any())).thenAnswer(
      (_) async => {
        'outcomes': [
          MosaicProjectWire.outcome(
            const MosaicPanelIntegrationOutcome(
              panelId: 101,
              panelIndex: 1,
              integratedMasterId: 55,
              status: MosaicPanelStatus.integrated,
              subCount: 12,
            ),
          ),
        ],
      },
    );

    final outcomes = await workflow.integratePanels(
      7,
      settings: IntegrationSettings.defaults,
    );

    expect(outcomes.single.integratedMasterId, 55);
    expect(outcomes.single.status, MosaicPanelStatus.integrated);
    expect(outcomes.single.subCount, 12);
  });
}
