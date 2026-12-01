import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'constellation_provider.dart';
import 'database_provider.dart';
import 'host_role.dart';
import '../backend/remote_host.dart' show HostLinkIdentity;
import '../services/mosaic/collaborative_mosaic_service.dart';
import '../services/mosaic_project_service.dart';
import '../services/mosaic_project_workflow.dart';
import '../utils/skotiq_data_directory.dart';
import 'post_session_integration_service_provider.dart';
import 'post_session_seam_provider.dart';

/// Provider for [MosaicProjectService], wiring the v45 mosaic DAOs, the targets
/// DAO (per-panel capture targets), the images DAO, the integrated-masters DAO,
/// the post-session integration service, and the post-session seam (which
/// carries `stitchMosaic`).
final mosaicProjectServiceProvider = Provider<MosaicProjectService>((ref) {
  return MosaicProjectService(
    db: ref.watch(databaseProvider),
    projectsDao: ref.watch(mosaicProjectsDaoProvider),
    panelsDao: ref.watch(mosaicPanelsDaoProvider),
    targetsDao: ref.watch(targetsDaoProvider),
    imagesDao: ref.watch(imagesDaoProvider),
    mastersDao: ref.watch(integratedMastersDaoProvider),
    integrationService: ref.watch(postSessionIntegrationServiceProvider),
    seam: ref.watch(postSessionSeamProvider),
  );
});

/// The mosaic data folder, `<data>/skotiq_mosaic`: panel masters and stitched
/// mosaics live under it, outside the OS temp folder.
///
/// Bounded: a platform channel that never answers becomes an error.
final mosaicArtifactsBaseDirProvider = FutureProvider<String>((ref) async {
  final supportDir = await resolveSkotiqDataDirectory().timeout(
    const Duration(seconds: 10),
  );
  return p.join(supportDir.path, 'skotiq_mosaic');
});

/// Durable mosaic project work: create, list, review, capture, integrate and
/// stitch, on the imaging host.
final mosaicProjectWorkflowProvider = hostRoleProvider<MosaicProjectWorkflow>(
  here: (ref) => LocalMosaicProjectWorkflow(
    service: ref.watch(mosaicProjectServiceProvider),
    projectsDao: ref.watch(mosaicProjectsDaoProvider),
    panelsDao: ref.watch(mosaicPanelsDaoProvider),
    mastersDao: ref.watch(integratedMastersDaoProvider),
    artifactsBaseDir: () => ref.read(mosaicArtifactsBaseDirProvider.future),
  ),
  linked: (ref, host) => LinkedMosaicProjectWorkflow(
    host: host.mosaics,
    hostIdentity: host.link.identity,
    previewCacheDir: () async => p.join(
      await ref.read(mosaicArtifactsBaseDirProvider.future),
      'host_previews',
    ),
  ),
  name: 'mosaicProjectWorkflowProvider',
);

/// The hub actions of a project kept in this process's database (publish,
/// claim, upload, assemble). Null on a client: its projects are the host's,
/// and the hub service writes this process's own rows.
final projectHubActionsProvider = hostRoleProvider<CollaborativeMosaicService?>(
  here: (ref) => ref.watch(collaborativeMosaicServiceProvider),
  linked: (ref, host) => null,
  name: 'projectHubActionsProvider',
);
