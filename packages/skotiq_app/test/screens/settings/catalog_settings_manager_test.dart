// The Catalogs page reads this machine's catalogs through
// catalogManagerProvider, and on a linked client this machine's download
// progress sits under this machine's heading, not above the imaging
// computer's.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/catalog_settings_screen.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';
import '../../harness/harness.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackendNotifier extends BackendNotifier {
  _PinnedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
  }
}

class _FakeCatalogManager extends Fake implements CatalogManager {
  _FakeCatalogManager({this.active = const {}, this.starObjects});

  final Map<SkyCatalog, DownloadProgress> active;
  final int? starObjects;

  @override
  Map<SkyCatalog, DownloadProgress> get activeDownloads => active;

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

_MockNetworkBackend _host() {
  final backend = _MockNetworkBackend();
  when(() => backend.eventStream).thenAnswer((_) => const Stream.empty());
  when(() => backend.serverHost).thenReturn('rig.local');
  when(() => backend.host.catalogs.getCatalogStatus()).thenAnswer(
    (_) async => const RemoteCatalogStatusResponse(
      catalogs: [],
      totalBytes: 0,
      dataDir: '/var/lib/skotiq/catalogs',
    ),
  );
  when(() => backend.host.catalogs.listAvailableCatalogs()).thenAnswer(
    (_) async => const <RemoteAvailableCatalog>[],
  );
  return backend;
}

Future<void> _pump(
  WidgetTester tester,
  CatalogManager manager, {
  SkotiqBackend? backend,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1000, 2400);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        catalogManagerProvider.overrideWithValue(manager),
        if (backend != null)
          backendProvider
              .overrideWith((ref) => _PinnedBackendNotifier(ref, backend)),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
          body: SettingsFormScope(narrow: true, child: CatalogSettingsScreen()),
        ),
      ),
    ),
  );
  for (var attempt = 0; attempt < 10; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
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

  testWidgets(
    'on a linked client this machine\'s download shows under this '
    'machine\'s heading',
    (tester) async {
      await _pump(
        tester,
        _FakeCatalogManager(
          active: {
            SkyCatalog.stars: const DownloadProgress.starting(SkyCatalog.stars),
          },
        ),
        backend: _host(),
      );

      final banner = find.textContaining('Downloading: ');
      expect(banner, findsOneWidget);
      expect(
        tester.getTopLeft(find.text('On this computer')).dy,
        lessThan(tester.getTopLeft(banner).dy),
        reason: 'the download belongs to this computer, not the imaging '
            'computer',
      );
      expect(
        tester.getTopLeft(banner).dy,
        lessThan(tester.getTopLeft(find.text('HYG star database')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
