// The settings editor writes destination configs the 9.5 editor wrote
// (test_fixtures/persisted_values/delivery_destination_configs.json, made by
// that editor through these same steps): every stored key survives a save,
// a host move drops the pin, and new rows carry only the fields typed.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/settings/delivery_settings.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../skotiq_core/test/harness/fixture.dart';
import '../../harness/harness.dart';

Finder _fields() => find.descendant(
      of: find.byType(SkotiqDialog),
      matching: find.byType(TextField),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the editor writes the configs the previous editor wrote',
      (tester) async {
    final defaultOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      defaultOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = defaultOnError);
    final base = fixture('persisted_values/delivery_destination_configs.json')
        as Map<String, dynamic>;
    final database = mockDatabase();
    addTearDown(database.close);
    final targets = DeliveryTargetsDao(database);
    final pinned = await targets.create(
      name: 'pinned',
      kind: ArtifactDestinationKind.sftp,
      configJson: jsonEncode({
        'host': 'office.local',
        'port': 22,
        'user': 'astro',
        'remoteDir': '/srv/astro/incoming',
        'hostKeyFingerprint': 'SHA256:fixtureFingerprint',
        'hostKey': 'ssh-ed25519 AAAAfixturekey',
        'digestCommand': 'sha256sum',
        'rigId': 'shed-rig',
        'futureOption': 3,
      }),
      content: {ArtifactContent.linearMasters},
    );
    final folder = await targets.create(
      name: 'nas',
      kind: ArtifactDestinationKind.watchedFolder,
      configJson: jsonEncode({
        'path': '/mnt/nas',
        'minFreeBytes': 1000,
        'rigId': '',
      }),
      content: {ArtifactContent.linearMasters},
    );
    await pumpAppScreen(
      tester,
      const DeliverySettings(),
      database: database,
      size: const Size(1280, 1400),
      extraOverrides: [
        secretsStoreProvider.overrideWithValue(
          SecretsStore(InMemorySecureKeyValueStore()),
        ),
        pairedDesktopReaderProvider.overrideWithValue(() async => []),
        deliverySweepRequestProvider.overrideWithValue(() async => null),
        watchedFolderExistsProvider.overrideWithValue((_) async => true),
      ],
    );
    Future<String> stored(bool Function(ArtifactDestination) which) async =>
        (await targets.readAll()).destinations.firstWhere(which).configJson;

    await tester.tap(find.byTooltip('Edit pinned'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await stored((d) => d.id == pinned), base['sftp_pinned_resaved']);

    await tester.tap(find.byTooltip('Edit pinned'));
    await tester.pumpAndSettle();
    await tester.enterText(_fields().at(1), 'new.local');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await stored((d) => d.id == pinned), base['sftp_moved_host']);

    await tester.tap(find.byTooltip('Edit nas'));
    await tester.pumpAndSettle();
    await tester.enterText(_fields().at(1), '/mnt/attic');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await stored((d) => d.id == folder), base['folder_edited']);

    await tester.tap(find.text('Add SFTP destination'));
    await tester.pumpAndSettle();
    await tester.enterText(_fields().at(0), 'office-pc');
    await tester.enterText(_fields().at(1), 'office.local');
    await tester.enterText(_fields().at(3), 'sean');
    await tester.enterText(_fields().at(4), '/srv/astro');
    await tester.tap(find.byType(SkotiqCheckbox).at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await stored((d) => d.name == 'office-pc'), base['sftp_added']);

    await tester.tap(find.text('Add watched folder'));
    await tester.pumpAndSettle();
    await tester.enterText(_fields().at(0), 'usb');
    await tester.enterText(_fields().at(1), '/mnt/usb');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(await stored((d) => d.name == 'usb'), base['folder_added']);
  });
}
