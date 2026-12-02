// On a linked client the Catalogs page holds both machines' catalogs, each
// under a heading naming the machine: the imaging computer's (what sky search
// from linked phones and browsers and its frame photometry read, with its
// download, verify and remove) and this machine's own. A device install is never shown as the rig's.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/widgets/settings_widgets.dart';
import 'package:skotiq_app/screens/settings/catalog_settings_screen.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/utils.dart';
import '../../../../skotiq_core/test/harness/linked_host.dart';

class _MockNetworkBackend extends MockLinkedBackend {}

class _PinnedBackendNotifier extends BackendNotifier {
  _PinnedBackendNotifier(super.ref, SkotiqBackend backend) {
    // ignore: invalid_use_of_protected_member
    state = backend;
    latest = this;
  }

  static _PinnedBackendNotifier? latest;

  // ignore: invalid_use_of_protected_member
  void use(SkotiqBackend backend) => state = backend;
}

RemoteCatalogStatusResponse _rigWith(String status) =>
    RemoteCatalogStatusResponse(
      catalogs: [
        for (final name in ['stars', 'dso', 'annotation'])
          RemoteCatalogStatus(name: name, status: status),
      ],
      totalBytes: 0,
      dataDir: '/var/lib/skotiq/catalogs',
    );

_MockNetworkBackend _host(RemoteCatalogStatusResponse status) {
  final backend = _MockNetworkBackend();
  when(() => backend.eventStream).thenAnswer((_) => const Stream.empty());
  when(() => backend.serverHost).thenReturn('rig.local');
  when(() => backend.host.catalogs.getCatalogStatus())
      .thenAnswer((_) async => status);
  when(() => backend.host.catalogs.listAvailableCatalogs()).thenAnswer(
    (_) async => const <RemoteAvailableCatalog>[],
  );
  when(() => backend.host.catalogs.runningDownloads())
      .thenAnswer((_) async => const []);
  return backend;
}

Future<void> _settle(WidgetTester tester) async {
  for (var attempt = 0; attempt < 10; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
}

Future<void> _pump(
  WidgetTester tester, {
  SkotiqBackend? backend,
  Size size = const Size(1000, 2400),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (backend != null)
          backendProvider
              .overrideWith((ref) => _PinnedBackendNotifier(ref, backend)),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
            body: SettingsFormScope(
                narrow: true, child: CatalogSettingsScreen())),
      ),
    ),
  );
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    if (find.text('HYG star database').evaluate().isNotEmpty) return;
  }
  expect(find.text('HYG star database'), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory catalogDirectory;

  setUpAll(() async {
    catalogDirectory = await Directory.systemTemp.createTemp(
      'skotiq_catalog_scope_test_',
    );
    await CatalogManager.instance.initialize(catalogDirectory.path);
  });

  setUp(() async {
    await for (final entity in catalogDirectory.list()) {
      await entity.delete(recursive: true);
    }
    await File(CatalogManager.instance.pathOf(SkyCatalog.stars)).writeAsString(
      'id,proper,ra,dec,mag\n1,Polaris,2.5,89.2,1.9\n',
    );
    await File(CatalogManager.instance.pathOf(SkyCatalog.dso)).writeAsString(
      'Name,RA,Dec,V-Mag\nNGC224,00:42:44,+41:16:09,3.4\n',
    );
  });

  tearDownAll(() async {
    if (await catalogDirectory.exists()) {
      await catalogDirectory.delete(recursive: true);
    }
  });

  testWidgets(
    'a rig without catalogs is shown as the imaging computer\'s, apart from '
    'this computer\'s install',
    (tester) async {
      await _pump(tester, backend: _host(_rigWith('missing')));
      await _settle(tester);

      expect(find.text('On the imaging computer (rig.local)'), findsOneWidget);
      expect(
        find.textContaining('No catalogs installed on the imaging computer'),
        findsOneWidget,
      );
      expect(find.text('On this computer'), findsOneWidget);
      expect(find.text('HYG star database'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('On the imaging computer (rig.local)')).dy,
        lessThan(tester.getTopLeft(find.text('On this computer')).dy),
      );
      expect(
        tester.getTopLeft(find.text('On this computer')).dy,
        lessThan(tester.getTopLeft(find.text('HYG star database')).dy),
        reason: 'the device install sits under this computer\'s heading',
      );
      expect(find.text('Manage rig catalogs'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the rig\'s installed catalogs are listed in its section',
      (tester) async {
    await _pump(
      tester,
      backend: _host(
        const RemoteCatalogStatusResponse(
          catalogs: [
            RemoteCatalogStatus(name: 'stars', status: 'installed'),
            RemoteCatalogStatus(name: 'dso', status: 'installed'),
            RemoteCatalogStatus(name: 'annotation', status: 'missing'),
          ],
          totalBytes: 42,
          dataDir: '/var/lib/skotiq/catalogs',
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('stars'), findsOneWidget);
    expect(find.text('dso'), findsOneWidget);
    expect(find.text('annotation'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'switching rigs shows the new rig\'s catalogs, not the last one\'s',
      (tester) async {
    await _pump(tester, backend: _host(_rigWith('installed')));
    await _settle(tester);
    expect(find.text('stars'), findsOneWidget);

    _PinnedBackendNotifier.latest!.use(_host(_rigWith('missing')));
    await _settle(tester);

    expect(find.text('stars'), findsNothing);
    expect(
      find.textContaining('No catalogs installed on the imaging computer'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a local session shows its own catalogs without machine headings',
      (tester) async {
    await _pump(tester);

    expect(find.text('Installed'), findsWidgets);
    expect(find.textContaining('On the imaging computer'), findsNothing);
    expect(find.text('On this computer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('on a phone the local catalogs are this device\'s', (
    tester,
  ) async {
    DeviceTraits.debugOverride = DeviceTraits.phone;
    addTearDown(() => DeviceTraits.debugOverride = null);
    await _pump(
      tester,
      backend: _host(_rigWith('installed')),
      size: const Size(400, 3600),
    );
    await _settle(tester);

    expect(find.text('On the imaging computer (rig.local)'), findsOneWidget);
    expect(find.text('On this device'), findsOneWidget);
    expect(
        find.textContaining('on this device (Go to, search)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
