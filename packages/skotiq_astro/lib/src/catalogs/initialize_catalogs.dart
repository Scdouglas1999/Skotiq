import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

import 'catalog_manager.dart';
import 'sky_catalog.dart';

final _log = Logger('skotiq.CatalogManager');

/// Starts the process's catalogs ([CatalogManager.instance]) in the
/// `catalogs` folder of [dataDirectory], with the catalogs that ship inside
/// the app ([builtIn]) and the nebula light table ([nebulaLight]).
///
/// The phone kept its catalogs in the data directory itself; those files move
/// into the folder the first time, unless the folder already has its own copy.
Future<void> initializeCatalogs(
  String dataDirectory, {
  Map<SkyCatalog, Future<List<int>> Function()> builtIn = const {},
  Future<String> Function()? nebulaLight,
}) async {
  final catalogDirectory = path.join(dataDirectory, 'catalogs');
  await _moveCatalogFiles(from: dataDirectory, to: catalogDirectory);
  await CatalogManager.instance.initialize(
    catalogDirectory,
    builtIn: builtIn,
    nebulaLight: nebulaLight,
  );
}

/// The names a catalog folder holds: each catalog's files and metadata
/// sidecar, the deep-star tiles and the orbital-element and TLE caches.
bool _isCatalogEntry(String name) =>
    _catalogNames.contains(name) ||
    (name.startsWith('tle_') && name.endsWith('.txt'));

final Set<String> _catalogNames = {
  for (final catalog in SkyCatalog.values) ...[
    ...catalog.candidateFileNames,
    catalog.metadataFileName,
  ],
  'deep_stars',
  'mpc_asteroids.txt',
  'mpc_comets.txt',
  'element_refresh_config.json',
  'element_refresh_metadata.json',
};

Future<void> _moveCatalogFiles({
  required String from,
  required String to,
}) async {
  final source = Directory(from);
  if (!await source.exists()) return;
  final entries = await source
      .list(followLinks: false)
      .where((entry) => _isCatalogEntry(path.basename(entry.path)))
      .toList();
  if (entries.isEmpty) return;
  await Directory(to).create(recursive: true);
  for (final entry in entries) {
    final target = path.join(to, path.basename(entry.path));
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      continue;
    }
    try {
      await entry.rename(target);
      _log.info('[Catalog] moved ${entry.path} into $to');
    } on FileSystemException catch (e) {
      _log.warning('[Catalog] could not move ${entry.path} into $to: $e');
    }
  }
}
