// The Catalogs page reads this machine's catalogs through
// catalogManagerProvider.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/catalog_settings_screen.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/providers.dart';
import '../../harness/harness.dart';

class _FakeCatalogManager extends Fake implements CatalogManager {
  _FakeCatalogManager({this.starObjects});

  final int? starObjects;

  @override
  Map<SkyCatalog, DownloadProgress> get activeDownloads => const {};

  @override
  Stream<DownloadProgress> get downloadProgress => const Stream.empty();

  @override
  Future<CatalogStatus> status(SkyCatalog catalog) async => CatalogStatus(
        catalog: catalog,
        state: catalog == SkyCatalog.stars && starObjects != null
            ? CatalogInstallStatus.installed
            : CatalogInstallStatus.missing,
        installedPath: catalog == SkyCatalog.stars && starObjects != null
            ? '/catalogs/stars.csv'
            : null,
        version: catalog == SkyCatalog.stars ? catalog.version : null,
        sizeBytes: 1024,
        objectCount: catalog == SkyCatalog.stars ? starObjects : null,
      );
}

void main() {
  late Directory catalogDirectory;

  setUpAll(() async {
    catalogDirectory = await Directory.systemTemp.createTemp(
      'catalog_settings_manager_test_',
    );
    await CatalogManager.instance.initialize(catalogDirectory.path);
  });

  tearDownAll(() async {
    if (await catalogDirectory.exists()) {
      await catalogDirectory.delete(recursive: true);
    }
  });

  testWidgets('the cards show the status of the provided catalog manager',
      (tester) async {
    await pumpAppScreen(
      tester,
      const CatalogSettingsScreen(),
      size: const Size(1400, 1400),
      settle: false,
      extraOverrides: [
        catalogManagerProvider
            .overrideWithValue(_FakeCatalogManager(starObjects: 4321)),
      ],
    );
    for (var attempt = 0; attempt < 10; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    expect(find.text('Installed'), findsOneWidget);
    expect(find.text('4.3k'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
