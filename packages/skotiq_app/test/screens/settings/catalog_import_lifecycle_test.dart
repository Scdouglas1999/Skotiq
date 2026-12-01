import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/catalog_settings_screen.dart';
import 'package:skotiq_astro/skotiq_astro.dart';

import '../../harness/fake_path_picker.dart';
import '../../harness/harness.dart';
import 'package:skotiq_app/services/path_picker_port.dart';

Future<void> _finishCatalogLoad(WidgetTester tester) async {
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    if (find.byTooltip('Import from file').evaluate().isNotEmpty) return;
  }
  expect(find.byTooltip('Import from file'), findsWidgets);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory catalogDirectory;

  setUpAll(() async {
    catalogDirectory = await Directory.systemTemp.createTemp(
      'skotiq_catalog_import_test_',
    );
    await CatalogManager.instance.initialize(catalogDirectory.path);
  });

  tearDownAll(() async {
    await catalogDirectory.delete(recursive: true);
  });

  testWidgets('catalog picker is single-flight and safe after screen disposal',
      (tester) async {
    final pick = Completer<XFile?>();
    var pickerCalls = 0;
    var importerCalls = 0;
    await pumpAppScreen(
      tester,
      const CatalogSettingsScreen(),
      size: const Size(1400, 1200),
      settle: false,
      extraOverrides: [
        pathPickerProvider.overrideWithValue(
          FakePathPicker(
            onOpenFile: (request) {
              pickerCalls++;
              return pick.future;
            },
          ),
        ),
        catalogCsvImporterProvider.overrideWithValue((path, catalog) async {
          importerCalls++;
        }),
      ],
    );
    await _finishCatalogLoad(tester);

    final importButton = find.byTooltip('Import from file').first;
    await tester.tap(importButton);
    await tester.tap(importButton);
    await tester.pump();

    expect(pickerCalls, 1);
    expect(find.text('Importing: Star catalog'), findsOneWidget);
    expect(find.text('Selecting a CSV file...'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    pick.complete(XFile('/late-stars.csv'));
    await tester.pump();
    await tester.pump();

    expect(importerCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('catalog picker failures are visible and unlock retry',
      (tester) async {
    await pumpAppScreen(
      tester,
      const CatalogSettingsScreen(),
      size: const Size(1400, 1200),
      settle: false,
      extraOverrides: [
        pathPickerProvider.overrideWithValue(
          FakePathPicker(
            onOpenFile: (request) async =>
                throw StateError('picker unavailable'),
          ),
        ),
      ],
    );
    await _finishCatalogLoad(tester);

    await tester.tap(find.byTooltip('Import from file').first);
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('picker unavailable'), findsOneWidget);
    expect(find.byTooltip('Import from file'), findsWidgets);
    expect(find.text('Importing: Star catalog'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('catalog import dispatches the selected path and type',
      (tester) async {
    final calls = <(String, SkyCatalog)>[];
    final picker = FakePathPicker.opening(XFile('/selected-stars.csv'));
    await pumpAppScreen(
      tester,
      const CatalogSettingsScreen(),
      size: const Size(1400, 1200),
      settle: false,
      extraOverrides: [
        pathPickerProvider.overrideWithValue(picker),
        catalogCsvImporterProvider.overrideWithValue((path, catalog) async {
          calls.add((path, catalog));
          throw const CatalogDownloadException(
            phase: 'install_from_file',
            message: 'Source file is empty',
          );
        }),
      ],
    );
    await _finishCatalogLoad(tester);

    await tester.tap(find.byTooltip('Import from file').first);
    await tester.pump();
    await tester.pump();

    expect(picker.lastRequest?.extensions, ['csv']);
    expect(picker.lastRequest?.confirmButtonText, 'Select');
    expect(calls, [('/selected-stars.csv', SkyCatalog.stars)]);
    expect(find.text('Import failed: Source file is empty'), findsOneWidget);
    expect(find.byTooltip('Import from file'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
