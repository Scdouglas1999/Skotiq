import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart';

/// The installed catalogs every catalog reader in the app asks.
final installedCatalogsProvider = Provider<InstalledCatalogs>(
  (_) => CatalogManager.instance,
);
