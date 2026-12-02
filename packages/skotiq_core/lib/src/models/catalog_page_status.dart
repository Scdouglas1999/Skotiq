import 'package:skotiq_astro/skotiq_astro.dart'
    show CatalogInstallStatus, CatalogStatus;

import 'backend/remote_catalog_models.dart';

/// What the Catalogs page says about one catalog, read the same way for this
/// machine's files and for the imaging computer's.
class CatalogPageStatus {
  const CatalogPageStatus({
    required this.state,
    this.version,
    this.sizeBytes = 0,
    this.objectCount,
    this.installedAt,
    this.errors = const [],
  });

  CatalogPageStatus.thisMachine(CatalogStatus status)
    : this(
        state: status.state,
        version: status.version,
        sizeBytes: status.sizeBytes,
        objectCount: status.objectCount,
        installedAt: status.installedAt,
        errors: status.errors,
      );

  CatalogPageStatus.host(RemoteCatalogStatus status)
    : this(
        state: status.state,
        version: status.version,
        sizeBytes: status.sizeBytes,
        objectCount: status.objectCount,
        installedAt: status.installedAt,
        errors: status.errors,
      );

  final CatalogInstallStatus state;
  final String? version;
  final int sizeBytes;
  final int? objectCount;
  final DateTime? installedAt;

  /// What is wrong with the files, as the machine holding them said.
  final List<String> errors;

  bool get isInstalled => state.isInstalled;

  bool get needsRepair => state.needsRepair;

  /// Whether any of the catalog's files are on disk to remove.
  bool get hasFiles => state != CatalogInstallStatus.missing;

  /// The word the page shows for [state].
  String get label => isInstalled
      ? 'Installed'
      : needsRepair
      ? 'Needs repair'
      : 'Not installed';
}
