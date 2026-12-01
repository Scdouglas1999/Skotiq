import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_remote_protocol/codec.dart';

import '../models/imaging/integrated_master.dart';
import '../models/imaging/mosaic_project.dart';
import 'mosaic_project_service.dart';
import 'mosaic_project_workflow.dart';

/// The `/api/mosaic/projects` bodies, written by the imaging host and read by
/// a linked client.
abstract final class MosaicProjectWire {
  static Map<String, dynamic> project(MosaicProject project) => {
    'id': project.id,
    'targetId': project.targetId,
    'name': project.name,
    'rows': project.rows,
    'cols': project.cols,
    'overlapPct': project.overlapPct,
    'positionAngleDeg': project.positionAngleDeg,
    'startCorner': project.startCorner.name,
    'serpentine': project.serpentine,
    'status': project.status.wire,
    'outputMasterId': project.outputMasterId,
    'createdAt': project.createdAt.toWireTime(),
    'updatedAt': project.updatedAt.toWireTime(),
    'hubMosaicId': project.hubMosaicId,
    'collabRole': project.collabRole,
    'collabStatus': project.collabStatus,
  };

  static MosaicProject projectFrom(Map<String, dynamic> json) {
    const at = 'mosaic project';
    return MosaicProject(
      id: requiredInt(json, 'id', at, min: 1),
      targetId: optionalInt(json, 'targetId', at, min: 0),
      name: requiredString(json, 'name', at, allowEmpty: true),
      rows: requiredInt(json, 'rows', at, min: 1),
      cols: requiredInt(json, 'cols', at, min: 1),
      overlapPct: requiredDouble(json, 'overlapPct', at),
      positionAngleDeg: requiredDouble(json, 'positionAngleDeg', at),
      startCorner: requiredEnum(
        json,
        'startCorner',
        at,
        MosaicStartCorner.values,
      ),
      serpentine: requiredBool(json, 'serpentine', at),
      status: MosaicProjectStatus.fromWire(requiredString(json, 'status', at)),
      outputMasterId: optionalInt(json, 'outputMasterId', at, min: 1),
      createdAt: requiredDate(json, 'createdAt', at),
      updatedAt: requiredDate(json, 'updatedAt', at),
      hubMosaicId: optionalString(json, 'hubMosaicId', at, allowEmpty: true),
      collabRole: optionalString(json, 'collabRole', at, allowEmpty: true),
      collabStatus: optionalString(json, 'collabStatus', at, allowEmpty: true),
    );
  }

  static Map<String, dynamic> panel(MosaicProjectPanel panel) => {
    'id': panel.id,
    'projectId': panel.projectId,
    'panelIndex': panel.panelIndex,
    'centerRa': panel.centerRa,
    'centerDec': panel.centerDec,
    'targetId': panel.targetId,
    'integratedMasterId': panel.integratedMasterId,
    'capturedCount': panel.capturedCount,
    'status': panel.status.wire,
    'assignedRigId': panel.assignedRigId,
    'assignedUserId': panel.assignedUserId,
    'claimToken': panel.claimToken,
    'uploadedMasterId': panel.uploadedMasterId,
  };

  static MosaicProjectPanel panelFrom(Map<String, dynamic> json) {
    const at = 'mosaic panel';
    return MosaicProjectPanel(
      id: optionalInt(json, 'id', at, min: 1),
      projectId: requiredInt(json, 'projectId', at, min: 1),
      panelIndex: requiredInt(json, 'panelIndex', at, min: 0),
      centerRa: requiredDouble(json, 'centerRa', at),
      centerDec: requiredDouble(json, 'centerDec', at),
      targetId: optionalInt(json, 'targetId', at, min: 0),
      integratedMasterId: optionalInt(json, 'integratedMasterId', at, min: 1),
      capturedCount: requiredInt(json, 'capturedCount', at, min: 0),
      status: MosaicPanelStatus.fromWire(requiredString(json, 'status', at)),
      assignedRigId: optionalString(json, 'assignedRigId', at),
      assignedUserId: optionalString(json, 'assignedUserId', at),
      claimToken: optionalString(json, 'claimToken', at),
      uploadedMasterId: optionalInt(json, 'uploadedMasterId', at, min: 1),
    );
  }

  static Map<String, dynamic> master(IntegratedMaster master) => {
    'id': master.id,
    'targetId': master.targetId,
    'name': master.name,
    'masterFitsPath': master.masterFitsPath,
    'previewPngPath': master.previewPngPath,
    'sidecarPath': master.sidecarPath,
    'rejectionMapPath': master.rejectionMapPath,
    'rejectionMapPreviewPath': master.rejectionMapPreviewPath,
    'coverageMapPath': master.coverageMapPath,
    'coverageMapPreviewPath': master.coverageMapPreviewPath,
    'status': master.status.wire,
    'accumulationMode': master.accumulationMode.wire,
    'channels': master.channels,
    'width': master.width,
    'height': master.height,
    'frameCount': master.frameCount,
    'totalIntegrationSeconds': master.totalIntegrationSeconds,
    'filter': master.filter,
    'settingsJson': master.settingsJson,
    'statsJson': master.statsJson,
    'createdAt': master.createdAt.toWireTime(),
    'updatedAt': master.updatedAt.toWireTime(),
    'wcsCrval1': master.wcsCrval1,
    'wcsCrval2': master.wcsCrval2,
    'wcsCrpix1': master.wcsCrpix1,
    'wcsCrpix2': master.wcsCrpix2,
    'wcsCd1_1': master.wcsCd1_1,
    'wcsCd1_2': master.wcsCd1_2,
    'wcsCd2_1': master.wcsCd2_1,
    'wcsCd2_2': master.wcsCd2_2,
    'backgroundExtractedPath': master.backgroundExtractedPath,
    'deconvolvedPath': master.deconvolvedPath,
    'starReducedPath': master.starReducedPath,
    'colorCalibratedPath': master.colorCalibratedPath,
  };

  static IntegratedMaster masterFrom(Map<String, dynamic> json) {
    const at = 'integrated master';
    String? path(String key) => optionalString(json, key, at);
    double? wcs(String key) => optionalDouble(json, key, at);
    return IntegratedMaster(
      id: requiredInt(json, 'id', at, min: 1),
      targetId: optionalInt(json, 'targetId', at, min: 0),
      name: requiredString(json, 'name', at, allowEmpty: true),
      masterFitsPath: path('masterFitsPath'),
      previewPngPath: path('previewPngPath'),
      sidecarPath: path('sidecarPath'),
      rejectionMapPath: path('rejectionMapPath'),
      rejectionMapPreviewPath: path('rejectionMapPreviewPath'),
      coverageMapPath: path('coverageMapPath'),
      coverageMapPreviewPath: path('coverageMapPreviewPath'),
      status: IntegratedMasterStatus.fromWire(
        requiredString(json, 'status', at),
      ),
      accumulationMode: AccumulationMode.fromWire(
        requiredString(json, 'accumulationMode', at),
      ),
      channels: requiredInt(json, 'channels', at, min: 0),
      width: requiredInt(json, 'width', at, min: 0),
      height: requiredInt(json, 'height', at, min: 0),
      frameCount: requiredInt(json, 'frameCount', at, min: 0),
      totalIntegrationSeconds: requiredDouble(
        json,
        'totalIntegrationSeconds',
        at,
      ),
      filter: optionalString(json, 'filter', at, allowEmpty: true),
      settingsJson: requiredString(json, 'settingsJson', at, allowEmpty: true),
      statsJson: requiredString(json, 'statsJson', at, allowEmpty: true),
      createdAt: requiredDate(json, 'createdAt', at),
      updatedAt: requiredDate(json, 'updatedAt', at),
      wcsCrval1: wcs('wcsCrval1'),
      wcsCrval2: wcs('wcsCrval2'),
      wcsCrpix1: wcs('wcsCrpix1'),
      wcsCrpix2: wcs('wcsCrpix2'),
      wcsCd1_1: wcs('wcsCd1_1'),
      wcsCd1_2: wcs('wcsCd1_2'),
      wcsCd2_1: wcs('wcsCd2_1'),
      wcsCd2_2: wcs('wcsCd2_2'),
      backgroundExtractedPath: path('backgroundExtractedPath'),
      deconvolvedPath: path('deconvolvedPath'),
      starReducedPath: path('starReducedPath'),
      colorCalibratedPath: path('colorCalibratedPath'),
    );
  }

  /// Panel masters travel as a list and are keyed by their own id again.
  static Map<String, dynamic> snapshot(MosaicProjectSnapshot snapshot) => {
    'project': switch (snapshot.project) {
      final project? => MosaicProjectWire.project(project),
      null => null,
    },
    'panels': [for (final p in snapshot.panels) panel(p)],
    'panelMasters': [for (final m in snapshot.panelMasters.values) master(m)],
    'stitchedMaster': switch (snapshot.stitchedMaster) {
      final stitched? => master(stitched),
      null => null,
    },
  };

  static MosaicProjectSnapshot snapshotFrom(Map<String, dynamic> json) {
    final project = json['project'];
    if (project == null) return const MosaicProjectSnapshot();
    final masters = [
      for (final m in _objects(json, 'panelMasters')) masterFrom(m),
    ];
    final stitched = json['stitchedMaster'];
    return MosaicProjectSnapshot(
      project: projectFrom(_object(project, 'project')),
      panels: [for (final p in _objects(json, 'panels')) panelFrom(p)],
      panelMasters: {for (final m in masters) m.id: m},
      stitchedMaster: stitched == null
          ? null
          : masterFrom(_object(stitched, 'stitchedMaster')),
    );
  }

  static Map<String, dynamic> design(MosaicProjectDesign design) => {
    'name': design.name,
    'centerRaHours': design.centerRaHours,
    'centerDecDegrees': design.centerDecDegrees,
    'rows': design.rows,
    'cols': design.cols,
    'overlapPercent': design.overlapPercent,
    'positionAngleDeg': design.positionAngleDeg,
    'panelWidthArcmin': design.panelWidthArcmin,
    'panelHeightArcmin': design.panelHeightArcmin,
    'startCorner': design.startCorner.name,
    'serpentine': design.serpentine,
    'disabledCells': [
      for (final cell in design.disabledCells)
        {'row': cell.row, 'col': cell.col},
    ],
    'targetId': design.targetId,
    'panelTargetIds': switch (design.panelTargetIds) {
      final ids? => [
        for (final MapEntry(:key, :value) in ids.entries)
          {'panelIndex': key, 'targetId': value},
      ],
      null => null,
    },
  };

  static MosaicProjectDesign designFrom(Map<String, dynamic> json) {
    const at = 'mosaic design';
    final panelTargets = json['panelTargetIds'] == null
        ? null
        : {
            for (final entry in _objects(json, 'panelTargetIds'))
              requiredInt(entry, 'panelIndex', at, min: 0): requiredInt(
                entry,
                'targetId',
                at,
                min: 1,
              ),
          };
    return MosaicProjectDesign(
      name: requiredString(json, 'name', at, allowEmpty: true),
      centerRaHours: requiredDouble(json, 'centerRaHours', at),
      centerDecDegrees: requiredDouble(json, 'centerDecDegrees', at),
      rows: requiredInt(json, 'rows', at, min: 1),
      cols: requiredInt(json, 'cols', at, min: 1),
      overlapPercent: requiredDouble(json, 'overlapPercent', at),
      positionAngleDeg: requiredDouble(json, 'positionAngleDeg', at),
      panelWidthArcmin: requiredDouble(json, 'panelWidthArcmin', at),
      panelHeightArcmin: requiredDouble(json, 'panelHeightArcmin', at),
      startCorner: requiredEnum(
        json,
        'startCorner',
        at,
        MosaicStartCorner.values,
      ),
      serpentine: requiredBool(json, 'serpentine', at),
      disabledCells: {
        for (final cell in _objects(json, 'disabledCells'))
          (
            row: requiredInt(cell, 'row', at, min: 0),
            col: requiredInt(cell, 'col', at, min: 0),
          ),
      },
      targetId: optionalInt(json, 'targetId', at, min: 1),
      panelTargetIds: panelTargets,
    );
  }

  static Map<String, dynamic> captureRequest(MosaicCaptureRequest request) => {
    'project': project(request.project),
    'panels': [for (final p in request.panels) panel(p)],
    'panelTargetIds': [
      for (final MapEntry(:key, :value) in request.panelTargetIds.entries)
        {'panelIndex': key, 'targetId': value},
    ],
  };

  static MosaicCaptureRequest captureRequestFrom(Map<String, dynamic> json) {
    const at = 'mosaic capture request';
    return MosaicCaptureRequest(
      project: projectFrom(_object(json['project'], 'project')),
      panels: [for (final p in _objects(json, 'panels')) panelFrom(p)],
      panelTargetIds: {
        for (final entry in _objects(json, 'panelTargetIds'))
          requiredInt(entry, 'panelIndex', at, min: 0): requiredInt(
            entry,
            'targetId',
            at,
            min: 0,
          ),
      },
    );
  }

  static Map<String, dynamic> outcome(MosaicPanelIntegrationOutcome outcome) =>
      {
        'panelId': outcome.panelId,
        'panelIndex': outcome.panelIndex,
        'integratedMasterId': outcome.integratedMasterId,
        'status': outcome.status.wire,
        'subCount': outcome.subCount,
        'note': outcome.note,
      };

  static MosaicPanelIntegrationOutcome outcomeFrom(Map<String, dynamic> json) {
    const at = 'mosaic panel outcome';
    return MosaicPanelIntegrationOutcome(
      panelId: requiredInt(json, 'panelId', at, min: 0),
      panelIndex: requiredInt(json, 'panelIndex', at, min: 0),
      integratedMasterId: optionalInt(json, 'integratedMasterId', at, min: 1),
      status: MosaicPanelStatus.fromWire(requiredString(json, 'status', at)),
      subCount: requiredInt(json, 'subCount', at, min: 0),
      note: optionalString(json, 'note', at, allowEmpty: true),
    );
  }

  static Map<String, dynamic> _object(Object? value, String key) {
    if (value is! Map) throw FormatException('$key must be an object');
    return Map<String, dynamic>.from(value);
  }

  static List<Map<String, dynamic>> _objects(
    Map<String, dynamic> json,
    String key,
  ) {
    final value = json[key];
    if (value is! List) throw FormatException('$key must be an array');
    return [for (final item in value) _object(item, '$key[]')];
  }
}
