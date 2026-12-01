import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;

import '../backend/network_backend.dart' show HostMosaics;
import '../utils/logging_service.dart';
import '../database/daos/integrated_masters_dao.dart';
import '../database/daos/mosaic_panels_dao.dart';
import '../database/daos/mosaic_projects_dao.dart';
import '../models/imaging/integrated_master.dart';
import '../models/imaging/integration_settings.dart';
import '../models/imaging/mosaic_project.dart';
import 'mosaic_project_service.dart';
import 'mosaic_project_wire.dart';

/// A durable mosaic project's work, done where the project lives: in this
/// process's database and data folder on the imaging host, or by the linked
/// host on a client.
abstract interface class MosaicProjectWorkflow {
  /// Every durable mosaic project, newest first.
  Future<List<MosaicProject>> listProjects();

  /// One consistent read of a project, its panels and their masters; a
  /// snapshot without a project when there is no project [projectId].
  Future<MosaicProjectSnapshot> load(int projectId);

  /// Persist [design] as a durable project and return its id.
  Future<int> createProject(MosaicProjectDesign design);

  /// Resolve the project's per-panel capture targets, hand them to
  /// [launcher], and mark the project capturing once the launcher accepts.
  Future<void> startCapture(
    int projectId, {
    required MosaicCaptureLauncher launcher,
  });

  /// Integrate every panel's captured subs into a per-panel master.
  Future<List<MosaicPanelIntegrationOutcome>> integratePanels(
    int projectId, {
    required IntegrationSettings settings,
  });

  /// Stitch the panel masters into the project's mosaic master.
  Future<void> stitchProject(int projectId);
}

/// What the review screen shows of one project.
class MosaicProjectSnapshot {
  const MosaicProjectSnapshot({
    this.project,
    this.panels = const [],
    this.panelMasters = const {},
    this.stitchedMaster,
  });

  final MosaicProject? project;

  /// Ordered by `panel_index`.
  final List<MosaicProjectPanel> panels;

  /// Each panel's master keyed by `integrated_masters.id`.
  final Map<int, IntegratedMaster> panelMasters;

  final IntegratedMaster? stitchedMaster;
}

/// A mosaic design to persist as a durable project: the values the Mosaic
/// Wizard draws over the sky.
class MosaicProjectDesign {
  const MosaicProjectDesign({
    required this.name,
    required this.centerRaHours,
    required this.centerDecDegrees,
    required this.rows,
    required this.cols,
    required this.overlapPercent,
    required this.positionAngleDeg,
    required this.panelWidthArcmin,
    required this.panelHeightArcmin,
    this.startCorner = MosaicStartCorner.topLeft,
    this.serpentine = true,
    this.disabledCells = const {},
    this.targetId,
    this.panelTargetIds,
  });

  final String name;
  final double centerRaHours;
  final double centerDecDegrees;
  final int rows;
  final int cols;
  final double overlapPercent;
  final double positionAngleDeg;

  /// One panel's field of view, in arcmin.
  final double panelWidthArcmin;
  final double panelHeightArcmin;

  /// Where capture starts and whether rows alternate direction; together they
  /// give each panel its capture-order index.
  final MosaicStartCorner startCorner;
  final bool serpentine;

  /// Grid cells (0-based row/col) left out of the project. The grid keeps its
  /// size, so the remaining panels keep their capture-order index.
  final Set<({int row, int col})> disabledCells;

  /// The framed region's `targets.id`; null for an ad-hoc center.
  final int? targetId;

  /// Existing `targets.id` per 0-based panel index for panels that reuse one;
  /// every other panel gets its own new target.
  final Map<int, int>? panelTargetIds;
}

/// Where a project's artifacts live under the mosaic data folder
/// ([artifactsBaseDir], `<data>/skotiq_mosaic`). `integrated_masters` rows
/// name these paths, so the layout must not change.
abstract final class MosaicArtifactPaths {
  /// A panel's master FITS: `<base>/project_<id>/panel_<index>.fits`. The
  /// preview and rejection map are derived from it by extension.
  static String panelMaster(
    String artifactsBaseDir,
    MosaicProjectPanel panel,
  ) => p.join(
    artifactsBaseDir,
    'project_${panel.projectId}',
    'panel_${panel.panelIndex}.fits',
  );

  /// A project's stitched-mosaic folder: `<base>/project_<id>`.
  static String stitchDirectory(
    String artifactsBaseDir,
    MosaicProject project,
  ) => p.join(artifactsBaseDir, 'project_${project.id}');
}

/// The workflow on the imaging host: this process's database, data folder and
/// [MosaicProjectService].
class LocalMosaicProjectWorkflow implements MosaicProjectWorkflow {
  LocalMosaicProjectWorkflow({
    required MosaicProjectService service,
    required MosaicProjectsDao projectsDao,
    required MosaicPanelsDao panelsDao,
    required IntegratedMastersDao mastersDao,
    required Future<String> Function() artifactsBaseDir,
  }) : _service = service,
       _projectsDao = projectsDao,
       _panelsDao = panelsDao,
       _mastersDao = mastersDao,
       _artifactsBaseDir = artifactsBaseDir;

  final MosaicProjectService _service;
  final MosaicProjectsDao _projectsDao;
  final MosaicPanelsDao _panelsDao;
  final IntegratedMastersDao _mastersDao;

  /// The mosaic data folder [MosaicArtifactPaths] lays artifacts out under.
  final Future<String> Function() _artifactsBaseDir;

  @override
  Future<List<MosaicProject>> listProjects() => _projectsDao.listAll();

  @override
  Future<MosaicProjectSnapshot> load(int projectId) async {
    final project = await _projectsDao.getById(projectId);
    if (project == null) return const MosaicProjectSnapshot();

    final panels = await _panelsDao.getForProject(projectId);
    final masters = <int, IntegratedMaster>{};
    for (final panel in panels) {
      final masterId = panel.integratedMasterId;
      if (masterId == null || masters.containsKey(masterId)) continue;
      final master = await _mastersDao.getById(masterId);
      if (master != null) masters[masterId] = master;
    }

    final outputMasterId = project.outputMasterId;
    final stitched = outputMasterId == null
        ? null
        : await _mastersDao.getById(outputMasterId);

    return MosaicProjectSnapshot(
      project: project,
      panels: panels,
      panelMasters: masters,
      stitchedMaster: stitched,
    );
  }

  @override
  Future<int> createProject(MosaicProjectDesign design) {
    final panelTargetIds = design.panelTargetIds;
    return _service.createProject(
      name: design.name,
      rows: design.rows,
      cols: design.cols,
      centerRa: design.centerRaHours,
      centerDec: design.centerDecDegrees,
      targetId: design.targetId,
      overlapPct: design.overlapPercent,
      positionAngleDeg: design.positionAngleDeg,
      startCorner: design.startCorner,
      serpentine: design.serpentine,
      panelWidthArcmin: design.panelWidthArcmin,
      panelHeightArcmin: design.panelHeightArcmin,
      panelTargetId: panelTargetIds == null
          ? null
          : (panelIndex) => panelTargetIds[panelIndex],
      disabledCells: design.disabledCells,
    );
  }

  @override
  Future<void> startCapture(
    int projectId, {
    required MosaicCaptureLauncher launcher,
  }) => _service.startCapture(projectId, launcher: launcher);

  @override
  Future<List<MosaicPanelIntegrationOutcome>> integratePanels(
    int projectId, {
    required IntegrationSettings settings,
  }) async {
    final base = await _artifactsBaseDir();
    return _service.integratePanels(
      projectId,
      settings: settings,
      outputFitsPathBuilder: (panel) =>
          MosaicArtifactPaths.panelMaster(base, panel),
    );
  }

  @override
  Future<void> stitchProject(int projectId) async {
    final project = await _projectsDao.getById(projectId);
    if (project == null) {
      throw ArgumentError('no mosaic project with id $projectId');
    }
    await _service.stitchProject(
      projectId,
      outputDirectory: MosaicArtifactPaths.stitchDirectory(
        await _artifactsBaseDir(),
        project,
      ),
    );
  }
}

/// The workflow on a linked client: the host keeps the project, runs the
/// integration and stitching, and serves its masters' previews, which are
/// copied into [previewCacheDir] so the review screen draws them from disk.
class LinkedMosaicProjectWorkflow implements MosaicProjectWorkflow {
  LinkedMosaicProjectWorkflow({
    required HostMosaics host,
    required String hostIdentity,
    required Future<String> Function() previewCacheDir,
  }) : _host = host,
       _hostFolder = hostIdentity.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_'),
       _previewCacheDir = previewCacheDir;

  final HostMosaics _host;

  /// One preview folder per host, so two hosts' master ids never share a
  /// copy.
  final String _hostFolder;
  final Future<String> Function() _previewCacheDir;

  @override
  Future<List<MosaicProject>> listProjects() async => [
    for (final json in await _host.mosaicListProjects())
      MosaicProjectWire.projectFrom(json),
  ];

  @override
  Future<MosaicProjectSnapshot> load(int projectId) async {
    final json = await _host.mosaicGetProject(projectId);
    if (json == null) return const MosaicProjectSnapshot();
    final cacheDir = await _previewCacheDir();
    Future<Object?> local(Object? master) async {
      if (master is! Map) return master;
      final copy = Map<String, dynamic>.from(master);
      copy['previewPngPath'] = await _cachedPreview(cacheDir, projectId, copy);
      // The overlays are host files the client has no copy of.
      copy['rejectionMapPreviewPath'] = null;
      copy['coverageMapPreviewPath'] = null;
      return copy;
    }

    final panelMasters = json['panelMasters'];
    final [stitched, ...masters] = await Future.wait([
      local(json['stitchedMaster']),
      if (panelMasters is List) ...panelMasters.map(local),
    ]);
    return MosaicProjectWire.snapshotFrom({
      ...json,
      'panelMasters': panelMasters is List ? masters : panelMasters,
      'stitchedMaster': stitched,
    });
  }

  /// How long one preview may take before the grid shows that panel without
  /// it; the next load fetches it again.
  static const previewTimeout = Duration(seconds: 15);

  /// The local copy of a master's host preview, or null when the host has
  /// none or it did not arrive. A copy is named by the host, the master's id
  /// and its last update, so a master that changes is fetched again.
  Future<String?> _cachedPreview(
    String cacheDir,
    int projectId,
    Map<String, dynamic> master,
  ) async {
    if (master['previewPngPath'] == null) return null;
    final masterId = master['id'];
    final updated = master['updatedAt'];
    if (masterId is! int || updated is! String) return null;
    final stamp = updated.replaceAll(RegExp(r'[^0-9]'), '');
    final file = File(
      p.join(cacheDir, _hostFolder, 'master_${masterId}_$stamp.png'),
    );
    if (await file.exists()) return file.path;
    try {
      final bytes = await _host
          .mosaicMasterPreview(projectId, masterId)
          .timeout(previewTimeout);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } on Exception catch (e) {
      Log.warning(
        'Mosaic project $projectId: the preview of master $masterId did not '
        'arrive from the host: $e',
        source: 'LinkedMosaicProjectWorkflow',
      );
      return null;
    }
  }

  @override
  Future<int> createProject(MosaicProjectDesign design) =>
      _host.mosaicCreateProject(MosaicProjectWire.design(design));

  @override
  Future<void> startCapture(
    int projectId, {
    required MosaicCaptureLauncher launcher,
  }) async {
    final request = MosaicProjectWire.captureRequestFrom(
      await _host.mosaicCaptureRequest(projectId),
    );
    await launcher(request);
    await _host.mosaicMarkCapturing(projectId);
  }

  @override
  Future<List<MosaicPanelIntegrationOutcome>> integratePanels(
    int projectId, {
    required IntegrationSettings settings,
  }) async {
    final result = await _host.mosaicIntegrate(projectId, settings.toJson());
    final outcomes = result['outcomes'];
    if (outcomes is! List) {
      throw const FormatException('mosaic integrate result has no outcomes');
    }
    return [
      for (final o in outcomes)
        MosaicProjectWire.outcomeFrom(Map<String, dynamic>.from(o as Map)),
    ];
  }

  @override
  Future<void> stitchProject(int projectId) => _host.mosaicStitch(projectId);
}
