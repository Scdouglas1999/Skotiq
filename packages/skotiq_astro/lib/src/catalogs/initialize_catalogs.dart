import 'catalog_manager.dart';
import 'sky_catalog.dart';

/// Starts the process's catalogs ([CatalogManager.instance]) in
/// [catalogDirectory], with the catalogs that ship inside the app
/// ([builtIn]) and the nebula light table ([nebulaLight]).
Future<void> initializeCatalogs(
  String catalogDirectory, {
  Map<SkyCatalog, Future<List<int>> Function()> builtIn = const {},
  Future<String> Function()? nebulaLight,
}) => CatalogManager.instance.initialize(
  catalogDirectory,
  builtIn: builtIn,
  nebulaLight: nebulaLight,
);
