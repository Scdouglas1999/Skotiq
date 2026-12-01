// The step model against what the engine publishes and renders:
// test_fixtures/darkroom_ops/catalog.json (the operation catalog, pinned by
// processing/src/darkroom/catalog_fixture_tests.rs) and
// test_fixtures/darkroom_ops/base_recipes.json (saved recipes the engine's
// compat test still renders).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/darkroom/recipe_sidecar.dart';
import 'package:skotiq_core/src/models/darkroom/recipe_step.dart';

import '../../harness/fixture.dart';

void main() {
  final catalog = fixture('darkroom_ops/catalog.json') as Map<String, dynamic>;
  final ops = (catalog['ops'] as List).cast<Map<String, dynamic>>();

  test('the op ids are the ones the engine registers', () {
    expect(DarkroomOpIds.all.toSet(), {for (final op in ops) op['id']});
    expect(DarkroomOpIds.all, hasLength(ops.length));
  });

  test('a new step is written at the version the engine registers', () {
    for (final op in ops) {
      expect(op['version'], kDarkroomOpVersion, reason: '${op['id']}');
    }
  });

  test('every saved recipe step reads back and writes the same JSON', () {
    final recipes =
        fixture('darkroom_ops/base_recipes.json') as Map<String, dynamic>;
    for (final MapEntry(key: name, value: entry) in recipes.entries) {
      final steps =
          ((entry as Map<String, dynamic>)['recipe']
                  as Map<String, dynamic>)['steps']
              as List;
      final decoded = decodeDarkroomSteps(jsonEncode(steps));
      expect(
        jsonDecode(jsonEncode([for (final s in decoded) s.toJson()])),
        steps,
        reason: name,
      );
      expect(darkroomStepCount(jsonEncode(steps)), steps.length);
    }
  });

  test('a step is written with the engine keys in the engine order', () {
    final step = DarkroomStep(
      opId: DarkroomOpIds.stretch,
      opVersion: 1,
      params: const {'d': 3.0},
      enabled: false,
    );
    expect(
      jsonEncode(step.toJson()),
      '{"opId":"stretch","opVersion":1,"params":{"d":3.0},"enabled":false}',
    );
  });

  test('a stored list that is not a step array is refused, and is no '
      'composite', () {
    expect(
      () => decodeDarkroomSteps('{"opId":"crop"}'),
      throwsA(isA<DarkroomRecipeFormatException>()),
    );
    expect(darkroomStepCount('not json'), isNull);
    expect(isCompositeStepsJson('not json'), isFalse);
    expect(
      isCompositeStepsJson(
        '[{"opId":"channel_combine","opVersion":1,"params":{},'
        '"enabled":true}]',
      ),
      isTrue,
    );
  });
}
