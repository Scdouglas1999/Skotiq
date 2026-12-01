// The stage rule over the engine's own catalog
// (test_fixtures/darkroom_ops/catalog.json, pinned by
// processing/src/darkroom/catalog_fixture_tests.rs).

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/darkroom/darkroom_catalog.dart';
import 'package:skotiq_core/src/models/darkroom/recipe_step.dart';
import 'package:skotiq_core/src/services/darkroom_autopilot/darkroom_replies.dart';

import '../../harness/fixture.dart';

DarkroomStep _step(String opId, {bool enabled = true, int version = 1}) =>
    DarkroomStep(
      opId: opId,
      opVersion: version,
      params: const {},
      enabled: enabled,
    );

void main() {
  final catalog = decodeDarkroomCatalog(
    fixture('darkroom_ops/catalog.json') as Map<String, dynamic>,
  );
  DarkroomOpSpec op(String id) => catalog.ops.firstWhere((o) => o.id == id);

  test('a linear step after a stretched one breaks the order', () {
    final steps = [
      _step(DarkroomOpIds.crop),
      _step(DarkroomOpIds.stretch),
      _step(DarkroomOpIds.saturation),
      _step(DarkroomOpIds.denoise),
    ];
    expect(catalog.stageOrderBreak(steps), (linear: 3, stretched: 1));
    expect(catalog.stageOrderBreak(steps.sublist(0, 3)), isNull);
  });

  test('a switched-off stretched step still counts', () {
    final steps = [
      _step(DarkroomOpIds.stretch, enabled: false),
      _step(DarkroomOpIds.backgroundExtract),
    ];
    expect(catalog.stageOrderBreak(steps), (linear: 1, stretched: 0));
  });

  test('an unregistered version carries no stage into the rule', () {
    final steps = [
      _step(DarkroomOpIds.stretch, version: 99),
      _step(DarkroomOpIds.denoise),
    ];
    expect(catalog.stageOf(steps.first), isNull);
    expect(catalog.stageOrderBreak(steps), isNull);
  });

  test('a new step goes where the order keeps every step in place', () {
    final steps = [
      _step(DarkroomOpIds.crop),
      _step(DarkroomOpIds.denoise),
      _step(DarkroomOpIds.stretch),
      _step(DarkroomOpIds.saturation),
    ];
    expect(catalog.insertIndexFor(steps, op(DarkroomOpIds.scnr)), 2);
    expect(catalog.insertIndexFor(steps, op(DarkroomOpIds.curves)), 4);
    expect(
      const DarkroomCatalog([]).insertIndexFor(steps, op(DarkroomOpIds.scnr)),
      4,
    );
  });
}
