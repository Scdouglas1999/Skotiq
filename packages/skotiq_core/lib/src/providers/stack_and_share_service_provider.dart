import 'dart:convert';

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../errors/bridge_error_message.dart';
import 'async_scope.dart';
import 'darkroom_build_service_provider.dart';
import 'output_locations_provider.dart';
import 'post_session_seam_provider.dart';
import 'backend_provider.dart';
import 'calibration_service_providers.dart';
import 'host_role.dart';
import 'dark_library_provider.dart';
import 'database_provider.dart';
import 'logging_service_provider.dart';
import '../services/stack_and_share_runner.dart';
import '../services/stack_and_share_service.dart';
import '../services/frame_header.dart';
import '../services/stacking_engine_seam.dart';
import 'stack_light_selector_provider.dart';
import 'stack_share_export_service_provider.dart';

/// Provider for the [StackAndShareService].
///
/// The service reads the selector, calibration, dark-library, DAO and
/// Darkroom build providers when a run needs them, so it follows the same
/// Drift instance and backend as the rest of the app, and so test overrides
/// flow through.
final stackAndShareServiceProvider = Provider<StackAndShareService>((ref) {
  ref.watch(backendProvider);
  final exportService = ref.watch(stackShareExportServiceProvider);
  return stackAndShareServiceFor(
    ref,
    persistPreview: ({required result, required rgba}) {
      return exportService.persistViewerPreview(result: result, rgba: rgba);
    },
  );
});

/// Runs Stack & Share where the frames are: here on the imaging host, on the
/// host for a linked client.
final stackAndShareRunnerProvider = hostRoleProvider<StackAndShareRunner>(
  here: (ref) => LocalStackAndShareRunner(
    service: ref.watch(stackAndShareServiceProvider),
    selector: () => ref.read(stackLightSelectorProvider),
  ),
  linked: (ref, host) => LinkedStackAndShareRunner(
    host: host.stackAndShare,
    results: host.liveStack,
    logger: ref.read(loggingServiceProvider),
  ),
  name: 'stackAndShareRunnerProvider',
);

/// A [StackAndShareService] for the backend that is current for [ref], reading
/// its collaborators through [ref]. It goes stale when the backend changes and
/// when [ref]'s provider is disposed or rebuilt. [readHeader], [cancelBuild]
/// and [registeredFraction] default to the native bridge.
StackAndShareService stackAndShareServiceFor(
  Ref ref, {
  StackingEngineSeam engine = const BridgeStackingEngineSeam(),
  StackResultPreviewPersister? persistPreview,
  FrameHeaderReader readHeader = readFrameHeader,
  Future<void> Function(String runId) cancelBuild = _cancelNativeBuild,
  Stream<double> Function()? registeredFraction,
}) => StackAndShareService(
  host: ref.providerBackendScope(),
  logger: ref.read(loggingServiceProvider),
  selector: () => ref.read(stackLightSelectorProvider),
  darkLibrary: () => ref.read(darkLibraryServiceProvider),
  imagesDao: () => ref.read(imagesDaoProvider),
  sessionsDao: () => ref.read(sessionsDaoProvider),
  resultsDao: () => ref.read(stackedResultsDaoProvider),
  calibrationSettings: () => ref.read(calibrationSettingsProvider),
  darkMatchTolerances: () => ref.read(darkLibraryMatchTolerancesProvider),
  darkroom: () => ref.read(darkroomBuildServiceProvider),
  workingFolder: () async =>
      (await ref.read(outputLocationsProvider.future)).darkroom,
  cancelBuild: cancelBuild,
  registeredFraction:
      registeredFraction ??
      () => ref
          .read(postSessionSeamProvider)
          .integrationProgress()
          .where((e) => e.phase == 'registering')
          .map((e) => e.fraction),
  readHeader: readHeader,
  engine: engine,
  persistPreview: persistPreview,
);

Future<void> _cancelNativeBuild(String runId) => bridgeJsonReply(
  () => bridge.apiPostSessionCancel(
    argsJson: jsonEncode({'runId': runId, 'op': 'cancel'}),
  ),
);
