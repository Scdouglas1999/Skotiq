import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:test/test.dart';

void main() {
  late Directory data;

  setUp(() async {
    data = await Directory.systemTemp.createTemp('initialize_catalogs_');
  });
  tearDown(() => data.delete(recursive: true));

  File at(String name) => File(path.join(data.path, name));
  File inCatalogs(String name) => File(path.join(data.path, 'catalogs', name));

  test(
    'the catalogs live in the catalogs folder of the data directory',
    () async {
      await initializeCatalogs(data.path);

      expect(
        CatalogManager.instance.catalogDirectory,
        path.join(data.path, 'catalogs'),
      );
    },
  );

  test('catalog files an older phone kept in the data directory move into '
      'the catalogs folder once, and nothing else moves', () async {
    await at('NGC.csv').writeAsString('dso rows');
    await at('dso_metadata.json').writeAsString('{}');
    await at('hyg_v42.csv').writeAsString('star rows');
    await at('tle_active.txt').writeAsString('tle');
    await at('mpc_comets.txt').writeAsString('comets');
    await Directory(path.join(data.path, 'deep_stars')).create();
    await at(path.join('deep_stars', 'manifest.json')).writeAsString('{}');
    await at('skotiq.db').writeAsString('not a catalog');

    await initializeCatalogs(data.path);

    for (final name in [
      'NGC.csv',
      'dso_metadata.json',
      'hyg_v42.csv',
      'tle_active.txt',
      'mpc_comets.txt',
      path.join('deep_stars', 'manifest.json'),
    ]) {
      expect(inCatalogs(name).existsSync(), isTrue, reason: name);
      expect(at(name).existsSync(), isFalse, reason: name);
    }
    expect(await inCatalogs('NGC.csv').readAsString(), 'dso rows');
    expect(at('skotiq.db').existsSync(), isTrue);
    expect(inCatalogs('skotiq.db').existsSync(), isFalse);
    expect(
      (await CatalogManager.instance.status(SkyCatalog.dso)).installedPath,
      inCatalogs('NGC.csv').path,
    );
  });

  test('a catalog already in the catalogs folder is kept', () async {
    await inCatalogs('NGC.csv').create(recursive: true);
    await inCatalogs('NGC.csv').writeAsString('current');
    await at('NGC.csv').writeAsString('older');

    await initializeCatalogs(data.path);

    expect(await inCatalogs('NGC.csv').readAsString(), 'current');
  });
}
