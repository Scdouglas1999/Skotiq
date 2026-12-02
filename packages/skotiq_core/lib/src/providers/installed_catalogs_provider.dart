import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart';

/// This process's catalog manager: what is installed, downloads, search.
final catalogManagerProvider = Provider<CatalogManager>(
  (_) => CatalogManager.instance,
);

/// The installed catalogs every catalog reader in the app asks.
final installedCatalogsProvider = Provider<InstalledCatalogs>(
  (ref) => ref.watch(catalogManagerProvider),
);
