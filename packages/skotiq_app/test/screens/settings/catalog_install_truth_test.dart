// Both sections of the Catalogs page say the same thing about the same files:
// a catalog is installed only when its data file and its metadata are whole.
// A catalog whose metadata is unreadable (partial) or whose data file is empty
// (corrupted) needs repair, on this machine and on the imaging computer.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/settings/catalog_settings_screen.dart';
import 'package:skotiq_app/screens/settings/widgets/host_catalogs_section.dart';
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

const _ngcCsv =
    'Name;Type;RA;Dec;Const;MajAx;MinAx;PosAng;B-Mag;V-Mag;J-Mag;H-Mag;K-Mag;'
    'SurfBr;Hubble;Pax;Pm-RA;Pm-Dec;RadVel;Redshift;Cstar U-Mag;Cstar B-Mag;'
    'Cstar V-Mag;M;NGC;IC;Cstar Names;Identifiers;Common names;NED notes;'
    'OpenNGC notes;Sources\n'
    'NGC0001;G;00:07:15.84;+27:42:29.1;Peg;1.59;1.07;112;;13.4;;;;;Sb;;;;;;;;;;;;;;;;;\n';

/// Lays out the catalog directory: OpenNGC with an unreadable metadata
/// sidecar (partial), an empty HYG file (corrupted), and, when [wholeGlade],
/// a GLADE+ file with readable metadata (installed).
Future<void> _layOut(Directory dir, {bool wholeGlade = false}) async {
  for (final entity in dir.listSync()) {
    entity.deleteSync(recursive: true);
  }
  final manager = CatalogManager.instance;
  await File(manager.pathOf(SkyCatalog.dso)).writeAsString(_ngcCsv);
  await File('${dir.path}/${SkyCatalog.dso.metadataFileName}')
      .writeAsString('{not json');
  await File(manager.pathOf(SkyCatalog.stars)).writeAsString('');
  if (wholeGlade) {
    await File(manager.pathOf(SkyCatalog.annotation)).writeAsString('x\n');
    await File('${dir.path}/${SkyCatalog.annotation.metadataFileName}')
        .writeAsString(jsonEncode({'version': '1', 'objectCount': 1}));
  }
}

/// The host's answer for the same files: its handler serializes the same
/// manager's statuses.
Future<_MockNetworkBackend> _hostServingThisDisk() async {
  final statuses = [
    for (final status in await CatalogManager.instance.statuses())
      RemoteCatalogStatus.fromJson(
        jsonDecode(jsonEncode(status.toJson())) as Map<String, dynamic>,
      ),
  ];
  final backend = _MockNetworkBackend();
  when(() => backend.eventStream).thenAnswer((_) => const Stream.empty());
  when(() => backend.serverHost).thenReturn('rig.local');
  when(() => backend.host.catalogs.getCatalogStatus()).thenAnswer(
    (_) async => RemoteCatalogStatusResponse(
      catalogs: statuses,
      totalBytes: 0,
      dataDir: '/catalogs',
    ),
  );
  when(() => backend.host.catalogs.listAvailableCatalogs()).thenAnswer(
    (_) async => [
      for (final catalog in SkyCatalog.values)
        RemoteAvailableCatalog(
          name: catalog.name,
          displayName: catalog.displayName,
          version: catalog.version,
          description: catalog.name,
          sizeBytes: 1024,
        ),
    ],
  );
  when(() => backend.host.catalogs.runningDownloads())
      .thenAnswer((_) async => const <RemoteJob>[]);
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

/// The card or tile around the first text naming [title].
Finder _panelOf(String title) => find
    .ancestor(of: find.text(title).first, matching: find.byType(SkotiqPanel))
    .first;

Finder _inPanel(String title, Finder matching) =>
    find.descendant(of: _panelOf(title), matching: matching);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('catalog_install_truth_');
    await CatalogManager.instance.initialize(dir.path);
  });

  tearDownAll(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets(
      'this machine reads a partial and a corrupted catalog as needing '
      'repair, not installed', (tester) async {
    await tester.runAsync(() => _layOut(dir, wholeGlade: true));
    await pumpAppScreen(
      tester,
      const CatalogSettingsScreen(),
      size: const Size(1400, 2400),
      settle: false,
    );
    await _settle(tester);

    for (final title in ['OpenNGC', 'HYG star database']) {
      expect(_inPanel(title, find.text('Installed')), findsNothing,
          reason: '$title is not whole on disk');
      expect(_inPanel(title, find.text('Needs repair')), findsOneWidget,
          reason: '$title has files on disk that need a fresh download');
    }
    expect(
      _inPanel('OpenNGC', find.text('Metadata file is malformed')),
      findsOneWidget,
    );
    expect(
      _inPanel('HYG star database', find.text('Catalog file is empty')),
      findsOneWidget,
    );
    expect(
      _inPanel('GLADE+ galaxy catalog', find.text('Installed')),
      findsOneWidget,
      reason: 'a whole catalog still reads as installed',
    );
    expect(find.text('Delete catalogs'), findsOneWidget,
        reason: 'files on disk can still be removed');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'the imaging computer reads the same files the same way and offers '
      'the download again', (tester) async {
    final backend = (await tester.runAsync(() async {
      await _layOut(dir, wholeGlade: true);
      return _hostServingThisDisk();
    }))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendProvider
              .overrideWith((ref) => _PinnedBackendNotifier(ref, backend)),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(
            body: SettingsFormScope(
              narrow: true,
              child: SingleChildScrollView(child: HostCatalogsSection()),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    for (final catalog in [SkyCatalog.dso, SkyCatalog.stars]) {
      final tile = find.ancestor(
        of: find.textContaining('Needs repair'),
        matching: find.byType(SkotiqPanel),
      );
      expect(
        find.descendant(
          of: tile,
          matching: find.text(catalog.displayName),
        ),
        findsOneWidget,
        reason: '${catalog.displayName} needs repair on the imaging computer',
      );
    }
    for (final catalog in [SkyCatalog.dso, SkyCatalog.stars]) {
      final offer = find.ancestor(
        of: find.text('Download again'),
        matching: find.byType(SkotiqPanel),
      );
      expect(
        find.descendant(of: offer, matching: find.text(catalog.displayName)),
        findsOneWidget,
        reason: 'a catalog that needs repair can be downloaded again',
      );
    }
    final whole = find.ancestor(
      of: find.text('Installed'),
      matching: find.byType(SkotiqPanel),
    );
    expect(
      find.descendant(
        of: whole,
        matching: find.text(SkyCatalog.annotation.displayName),
      ),
      findsWidgets,
      reason: 'a whole catalog still reads as installed',
    );
    expect(tester.takeException(), isNull);
  });
}
