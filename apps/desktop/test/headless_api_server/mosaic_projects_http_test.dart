// A linked client's mosaic workflow against a real host: the client's
// NetworkBackend talks over a socket to the host's route table, middleware and
// job manager, so every `/api/mosaic/projects` path, method and body is the
// one the two sides really agree on.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show MosaicStartCorner;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/skotiq_remote_protocol.dart'
    show skotiqRelease;

import '../headless_api/handler_test_helpers.dart';

/// The host's own workflow, with integration and stitching answered by the
/// test (they need the native pipeline) and a stitched master whose preview
/// is [stitchedPreview].
class _HostWorkflow implements MosaicProjectWorkflow {
  _HostWorkflow(this._local, this.stitchedPreview);

  final MosaicProjectWorkflow _local;
  final String stitchedPreview;
  final stitched = <int>[];

  @override
  Future<List<MosaicProject>> listProjects() => _local.listProjects();

  @override
  Future<int> createProject(MosaicProjectDesign design) =>
      _local.createProject(design);

  @override
  Future<void> startCapture(
    int projectId, {
    required MosaicCaptureLauncher launcher,
  }) => _local.startCapture(projectId, launcher: launcher);

  @override
  Future<MosaicProjectSnapshot> load(int projectId) async {
    final snapshot = await _local.load(projectId);
    if (snapshot.project == null || stitched.isEmpty) return snapshot;
    return MosaicProjectSnapshot(
      project: snapshot.project,
      panels: snapshot.panels,
      panelMasters: snapshot.panelMasters,
      stitchedMaster: IntegratedMaster(
        id: 90,
        targetId: null,
        name: 'stitched',
        masterFitsPath: null,
        previewPngPath: stitchedPreview,
        sidecarPath: null,
        rejectionMapPath: null,
        status: IntegratedMasterStatus.finalized,
        accumulationMode: AccumulationMode.batch,
        channels: 1,
        width: 10,
        height: 10,
        frameCount: 2,
        totalIntegrationSeconds: 120,
        filter: null,
        settingsJson: '{}',
        statsJson: '{}',
        createdAt: DateTime.utc(2026, 12),
        updatedAt: DateTime.utc(2026, 12),
      ),
    );
  }

  @override
  Future<List<MosaicPanelIntegrationOutcome>> integratePanels(
    int projectId, {
    required IntegrationSettings settings,
  }) async => [
    MosaicPanelIntegrationOutcome(
      panelId: 1,
      panelIndex: 0,
      integratedMasterId: null,
      status: MosaicPanelStatus.failed,
      subCount: 0,
      note: 'no subs (combine ${settings.combine.name})',
    ),
  ];

  @override
  Future<void> stitchProject(int projectId) async => stitched.add(projectId);
}

void main() {
  late Directory temp;
  late ProviderContainer hostContainer;
  late HeadlessApiServer server;
  late _HostWorkflow hostWorkflow;
  late NetworkBackend client;
  late LinkedMosaicProjectWorkflow linked;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('mosaic_http_');
    final preview = File('${temp.path}/stitched.png')
      ..writeAsBytesSync([137, 80, 78, 71, 1]);
    hostContainer = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: skotiqRelease, buildNumber: 1),
        ),
        mosaicArtifactsBaseDirProvider.overrideWith(
          (ref) async => '${temp.path}/host_mosaic',
        ),
        mosaicProjectWorkflowProvider.overrideWith((ref) {
          return hostWorkflow = _HostWorkflow(
            LocalMosaicProjectWorkflow(
              service: ref.watch(mosaicProjectServiceProvider),
              projectsDao: ref.watch(mosaicProjectsDaoProvider),
              panelsDao: ref.watch(mosaicPanelsDaoProvider),
              mastersDao: ref.watch(integratedMastersDaoProvider),
              artifactsBaseDir: () async => '${temp.path}/host_mosaic',
            ),
            preview.path,
          );
        }),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: hostContainer,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    await server.start();
    client = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: server.actualPort,
      scheme: 'http',
      authToken: 'admin-token',
      autoConnectWebSocket: false,
    );
    linked = LinkedMosaicProjectWorkflow(
      host: client.remoteHost!.mosaics,
      hostIdentity: 'http://127.0.0.1:${server.actualPort}|',
      previewCacheDir: () async => '${temp.path}/client_cache',
    );
  });

  tearDown(() async {
    client.dispose();
    await server.stop();
    hostContainer.dispose();
    temp.deleteSync(recursive: true);
  });

  test(
    'create, read, capture, integrate, stitch and preview over HTTP',
    () async {
      final id = await linked.createProject(
        const MosaicProjectDesign(
          name: 'Veil',
          centerRaHours: 20.85,
          centerDecDegrees: 31.2,
          rows: 1,
          cols: 2,
          overlapPercent: 15,
          positionAngleDeg: 10,
          panelWidthArcmin: 120,
          panelHeightArcmin: 80,
          startCorner: MosaicStartCorner.bottomLeft,
        ),
      );

      expect([for (final p in await linked.listProjects()) p.id], [id]);
      final read = await linked.load(id);
      expect(read.project!.name, 'Veil');
      expect(read.project!.startCorner, MosaicStartCorner.bottomLeft);
      expect(read.panels, hasLength(2));
      expect((await linked.load(id + 100)).project, isNull);

      MosaicCaptureRequest? launched;
      await linked.startCapture(id, launcher: (r) async => launched = r);
      expect(launched!.panelTargetIds.keys, [0, 1]);
      expect(
        (await linked.load(id)).project!.status,
        MosaicProjectStatus.capturing,
      );

      final outcomes = await linked.integratePanels(
        id,
        settings: IntegrationSettings.defaults,
      );
      expect(outcomes.single.status, MosaicPanelStatus.failed);
      expect(outcomes.single.note, startsWith('no subs'));

      await linked.stitchProject(id);
      expect(hostWorkflow.stitched, [id]);

      final stitched = (await linked.load(id)).stitchedMaster!;
      expect(stitched.previewPngPath, startsWith('${temp.path}/client_cache'));
      expect(File(stitched.previewPngPath!).readAsBytesSync(), [
        137,
        80,
        78,
        71,
        1,
      ]);
    },
  );
}
