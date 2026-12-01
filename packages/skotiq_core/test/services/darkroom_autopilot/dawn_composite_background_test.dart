// A color composite's draft keeps the engine's decision to leave the
// background fit out: the combination flattened each master's sky already
// (test_fixtures/ffi_replies/darkroom_composite.json, written by
// processing/src/darkroom/composite_tests.rs from a real registry reply).

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

import '../../harness/reply_fixture.dart';

/// Answers the registry with the engine's composite sample and reports every
/// step a preview stops after as applied.
class _EngineComposite implements DarkroomSeam {
  final previews = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> registry(Map<String, dynamic> args) async =>
      replyFixtureObject('darkroom_composite');

  @override
  Future<DarkroomRenderedPreview> renderPreview({
    required String recipeJson,
    required Map<String, dynamic> context,
  }) async {
    final recipe = jsonDecode(recipeJson) as Map<String, dynamic>;
    previews.add(recipe);
    final steps = recipe['steps'] as List;
    final stopAfter = context['stopAfter'] as int? ?? steps.length - 1;
    return DarkroomRenderedPreview(
      width: 1,
      height: 1,
      isColor: true,
      rgba: Uint8List(4),
      report: {
        'report': {
          'steps': [
            for (var i = 0; i <= stopAfter; i++)
              {
                'index': i,
                'opId': (steps[i] as Map)['opId'],
                'outcome': 'applied',
              },
          ],
        },
      },
    );
  }

  @override
  Future<Map<String, dynamic>> renderExport({
    required String recipeJson,
    required Map<String, dynamic> args,
  }) async => {};

  @override
  Future<Map<String, dynamic>> validate({
    required String recipeJson,
    required Map<String, dynamic> context,
  }) async => {};

  @override
  Future<Map<String, dynamic>> cancel(Map<String, dynamic> args) async => {};
}

DawnMaster _master(int id, String filter) => DawnMaster(
  masterId: id,
  targetId: 7,
  name: 'M 31 · $filter',
  filter: filter,
  masterFitsPath: '/masters/${filter}_master.fits',
  channels: 1,
  width: 512,
  height: 384,
  frameCount: 16,
  totalIntegrationSeconds: 1800,
);

void main() {
  test('a composite draft does not put back the background fit the engine '
      'left out', () async {
    final darkroom = _EngineComposite();
    final composite = await DawnDraftBuilder(darkroom: darkroom).buildComposite(
      masters: [
        _master(1, 'Luminance'),
        _master(2, 'Red'),
        _master(3, 'Green'),
        _master(4, 'Blue'),
      ],
      recipeId: 'job-1-composite-7',
      photometry: (_) =>
          const DawnPhotometry.unavailable('no catalog for this field'),
      renderId: 'render-1',
    );
    final draft = composite.draft!;

    expect(draft.indexOfOp(DarkroomOpIds.backgroundExtract), -1);
    final background = draft.notes.where(
      (n) => n.opId == DarkroomOpIds.backgroundExtract,
    );
    expect(background.map((n) => n.outcome), ['omitted']);
    expect(background.single.reason, contains('already flattened each master'));
    for (final recipe in darkroom.previews) {
      expect([
        for (final s in recipe['steps'] as List) (s as Map)['opId'],
      ], isNot(contains(DarkroomOpIds.backgroundExtract)));
    }
  });
}
