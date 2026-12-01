// Sequences that Planetarium > Lists > Export to Sequence saved before it
// built real target headers: one `specificType: 'target'` row per list item
// with `{ra, dec, catalogId}` properties, no root and no parent.

import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SkotiqDatabase db;
  late SequenceRepository repo;

  setUp(() {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    repo = LocalSequenceRepository(db.sequencesDao);
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> writeListExport(
    List<(String, double, double, String?)> items,
  ) async {
    final dao = db.sequencesDao;
    final sequenceId = await dao.createSequence(
      SequencesCompanion.insert(
        name: 'Winter targets',
        isTemplate: const Value(false),
      ),
    );
    for (var i = 0; i < items.length; i++) {
      final (name, ra, dec, catalogId) = items[i];
      await dao.createNode(
        SequenceNodesCompanion.insert(
          nodeId: 'target_1767225600000000_$i',
          sequenceId: sequenceId,
          nodeType: 'target',
          specificType: 'target',
          name: name,
          properties: Value(
            jsonEncode({
              'ra': ra,
              'dec': dec,
              if (catalogId != null) 'catalogId': catalogId,
            }),
          ),
          orderIndex: Value(i),
        ),
      );
    }
    return sequenceId;
  }

  test('a list export saved before target headers opens as targets under a '
      'root', () async {
    final id = await writeListExport([
      ('Orion Nebula', 5.588, -5.391, 'M42'),
      ('Andromeda Galaxy', 0.712, 41.269, null),
    ]);

    final sequence = await repo.loadSequence(id);

    expect(sequence, isNotNull);
    final rootId = sequence!.rootNodeId;
    expect(rootId, isNotNull);
    final root = sequence.nodes[rootId];
    expect(root, isA<InstructionSetNode>());
    final targets = sequence.childrenOf(rootId!);
    expect(targets.map((n) => n.name), ['Orion Nebula', 'Andromeda Galaxy']);
    final orion = targets.first as TargetHeaderNode;
    expect(orion.targetName, 'Orion Nebula');
    expect(orion.raHours, 5.588);
    expect(orion.decDegrees, -5.391);
    expect(orion.parentId, rootId);
    final andromeda = targets.last as TargetHeaderNode;
    expect(andromeda.raHours, 0.712);
    expect(andromeda.decDegrees, 41.269);
  });

  test('a list export saved again is stored as target headers', () async {
    final id = await writeListExport([('Orion Nebula', 5.588, -5.391, 'M42')]);

    final loaded = await repo.loadSequence(id);
    await repo.saveSequence(loaded!);

    final rows = await db.sequencesDao.getNodesForSequence(id);
    final target = rows.singleWhere((r) => r.name == 'Orion Nebula');
    expect(target.specificType, NodeKinds.targetHeader.wireName);
    expect(target.parentNodeId, loaded.rootNodeId);
    final props = jsonDecode(target.properties) as Map<String, dynamic>;
    expect(props['raHours'], 5.588);
    expect(props['decDegrees'], -5.391);
    expect(props['targetName'], 'Orion Nebula');

    final reloaded = await repo.loadSequence(id);
    expect(reloaded!.rootNodeId, loaded.rootNodeId);
    expect(
      (reloaded.childrenOf(reloaded.rootNodeId!).single as TargetHeaderNode)
          .raHours,
      5.588,
    );
  });

  test('two old list exports open with roots of their own', () async {
    final first = await writeListExport([
      ('Orion Nebula', 5.588, -5.391, 'M42'),
    ]);
    final second = await writeListExport([
      ('Andromeda Galaxy', 0.712, 41.269, null),
    ]);

    final a = (await repo.loadSequence(first))!;
    final b = (await repo.loadSequence(second))!;

    expect(a.rootNodeId, isNot(b.rootNodeId));
    await repo.saveSequence(a);
    await repo.saveSequence(b);
    final rows = await db.sequencesDao.getNodesForSequence(second);
    expect(
      rows.where((r) => r.parentNodeId == b.rootNodeId).map((r) => r.name),
      ['Andromeda Galaxy'],
    );
  });

  test('an unknown node type still refuses the whole sequence', () async {
    final dao = db.sequencesDao;
    final id = await dao.createSequence(
      SequencesCompanion.insert(name: 'Broken'),
    );
    await dao.createNode(
      SequenceNodesCompanion.insert(
        nodeId: 'x',
        sequenceId: id,
        nodeType: 'instruction',
        specificType: 'noSuchKind',
        name: 'x',
      ),
    );

    await expectLater(repo.loadSequence(id), throwsStateError);
  });
}
