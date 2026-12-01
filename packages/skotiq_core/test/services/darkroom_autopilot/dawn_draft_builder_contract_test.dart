// The draft builder's operation facts against what the engine publishes:
// `test_fixtures/darkroom_ops/catalog.json` (the operation catalogue, pinned by
// `catalog_fixture_tests.rs`) and `test_fixtures/ffi_replies/
// darkroom_render_preview.json` (a preview's step report, pinned by the
// processing crate's `darkroom_render_preview_reply_fixture`).
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/darkroom/recipe_step.dart';
import 'package:skotiq_core/src/services/darkroom_autopilot/darkroom_replies.dart';
import 'package:skotiq_core/src/services/darkroom_autopilot/dawn_draft_builder.dart';

import '../../harness/fixture.dart';

Map<String, Map<String, dynamic>> _catalogOps() {
  final catalog = fixture('darkroom_ops/catalog.json') as Map<String, dynamic>;
  return {
    for (final op in catalog['ops'] as List)
      (op as Map<String, dynamic>)['id'] as String: op,
  };
}

Map<String, dynamic> _param(Map<String, dynamic> op, String name) =>
    (op['params'] as List).cast<Map<String, dynamic>>().firstWhere(
      (p) => p['name'] == name,
      orElse: () => fail('${op['id']} publishes no parameter $name'),
    );

void main() {
  final ops = _catalogOps();

  test('every operation the draft names is in the catalogue', () {
    for (final id in [
      ...kDraftStepOrder,
      ...kIdentityAtDefaults,
      DarkroomOpIds.channelCombine,
    ]) {
      expect(ops.keys, contains(id));
    }
  });

  test('the draft orders every operation and never puts a linear step after '
      'a stretched one', () {
    expect(kDraftStepOrder.toSet(), ops.keys.toSet());
    var stretched = false;
    for (final id in kDraftStepOrder) {
      final stage = ops[id]!['stage'];
      if (stage == 'stretched') stretched = true;
      expect(
        stretched && stage == 'linear',
        isFalse,
        reason: '$id is linear and sits after a stretched step',
      );
    }
  });

  test('the re-measured stretch parameters are the stretch\'s own', () {
    for (final name in kStretchMeasuredParams) {
      _param(ops['stretch']!, name);
    }
  });

  test('the background retry halves the documented sample spacing', () {
    final spacing = _param(ops['background_extract']!, 'sampleSpacing');
    expect(kBackgroundRetrySampleSpacing, (spacing['default'] as num) / 2);
    expect(
      kBackgroundRetrySampleSpacing,
      greaterThanOrEqualTo(spacing['min'] as num),
    );
  });

  test('the operations left out at their defaults are the identity there', () {
    expect(_param(ops['saturation']!, 'amount')['default'], 0.0);
    final curves = ops['curves']!;
    expect(_param(curves, 'x')['default'], _param(curves, 'y')['default']);
  });

  test('the color step offers the average-star balance the draft falls '
      'back to', () {
    final reference = _param(ops['color_calibrate']!, 'whiteReference');
    expect(reference['allowed'], contains('averageStar'));
  });

  test('the pinned parameters are read from the preview reply as the engine '
      'writes them', () {
    final reply =
        fixture('ffi_replies/darkroom_render_preview.json')
            as Map<String, dynamic>;
    final step =
        ((reply['report'] as Map<String, dynamic>)['steps'] as List).first
            as Map<String, dynamic>;
    final pinned = darkroomReportedStep(
      reply,
      step['index'] as int,
    )?.pinnedParams;
    expect(pinned, step['pinnedParams']);
    expect(pinned!['channelScale'], isA<List>());
    expect(pinned, contains('channelOffset'));
  });
}
