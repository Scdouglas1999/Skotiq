// A linked client's Planetarium > Lists > Export to Sequence reaches the host
// as one save-full request. The host must store it and give it back as target
// headers under a root.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_app/services/observing_list_sequence.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api/handlers/sequence_management_handlers.dart';

import 'handler_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the host saves a linked list export as target headers', () async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final handlers = SequenceManagementHandlers(container);
    final now = DateTime(2026, 12, 1);
    final sequence = observingListSequence('Spring galaxies', [
      ObservingListItem(
        id: 1,
        listId: 1,
        objectName: 'Whirlpool Galaxy',
        catalogId: 'M51',
        ra: 13.498,
        dec: 47.195,
        sortOrder: 0,
        addedAt: now,
      ),
      ObservingListItem(
        id: 2,
        listId: 1,
        objectName: 'Sombrero Galaxy',
        catalogId: 'M104',
        ra: 12.666,
        dec: -11.623,
        sortOrder: 1,
        addedAt: now,
      ),
    ]);

    // The body RemoteSequenceRepository.saveSequence sends through
    // HostSequenceLibrary.saveFullSequence for a new sequence.
    final response = await translateHandlerErrors(
      handlers.handleSaveFullSequence(
        Request(
          'POST',
          Uri.parse('http://localhost/api/sequence-management/save-full'),
          body: jsonEncode({
            'sequence': SequenceFileService().sequenceToMap(sequence),
            'isTemplate': false,
          }),
          headers: {'Content-Type': 'application/json'},
        ),
      ),
    );

    expect(response.statusCode, HttpStatus.ok);
    final id = (jsonDecode(await response.readAsString()) as Map)['id'] as int;
    final loaded = await container
        .read(sequenceRepositoryProvider)
        .loadSequence(id);
    final targets = loaded!
        .childrenOf(loaded.rootNodeId!)
        .cast<TargetHeaderNode>();
    expect(targets.map((t) => (t.targetName, t.raHours, t.decDegrees)), [
      ('Whirlpool Galaxy', 13.498, 47.195),
      ('Sombrero Galaxy', 12.666, -11.623),
    ]);
  });
}
