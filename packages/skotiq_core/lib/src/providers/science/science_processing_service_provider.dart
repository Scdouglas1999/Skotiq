import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../services/local_imaging_records.dart';
import '../../services/science/science_processing_service.dart';
import '../app_version_provider.dart';
import '../backend_provider.dart';
import '../database_provider.dart';
import '../logging_service_provider.dart';
import '../science_provider.dart';
import '../science_status_provider.dart';
import '../settings_provider.dart';
import 'default_science_backend_provider.dart';
import 'photometric_catalog_service_provider.dart';
import 'photometric_transform_service_provider.dart';

/// What [ScienceProcessingService] reads, from this container's providers.
ScienceProcessingDeps scienceProcessingDepsOf(Ref ref) => ScienceProcessingDeps(
  scienceDao: () => ref.read(scienceDaoProvider),
  imagingRecords: () => ref.read(imagingRecordsProvider),
  scienceBackend: () => ref.read(scienceBackendProvider),
  logger: () => ref.read(loggingServiceProvider),
  status: () => ref.read(scienceProcessingStatusTrackerProvider),
  settingsDao: () => ref.read(settingsDaoProvider),
  scienceSettings: () => ref.read(scienceSettingsProvider.future),
  sessionConfig: (sessionId) =>
      ref.read(scienceSessionConfigProvider(sessionId).future),
  photometrySelection: () =>
      ref.read(sciencePhotometrySelectionProvider.future),
  visualizationPrefs: () => ref.read(scienceVisualizationPrefsProvider.future),
  photometricTransforms: () => ref.read(photometricTransformServiceProvider),
  photometricCatalog: () => ref.read(photometricCatalogServiceProvider),
  appSettings: () => ref.read(appSettingsProvider).valueOrNull,
  appVersionLabel: () => ref.read(appVersionLabelProvider),
  hostLocal: () => ref.read(hostLocalBackendProvider),
);

final scienceProcessingServiceProvider = Provider<ScienceProcessingService>(
  (ref) => ScienceProcessingService(scienceProcessingDepsOf(ref)),
);
