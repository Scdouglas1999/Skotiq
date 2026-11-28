// A region belongs to the frame its first box was drawn on. The live view keeps
// replacing the frame on screen, so the draft remembers that frame's capture
// start and the host is asked to anchor on that frame, not on a later one.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/depthlock/depthlock_region_layer.dart';

void main() {
  final first = DateTime.utc(2026, 11, 28, 4, 12, 9, 431);
  final later = first.add(const Duration(seconds: 3));

  test('the draft keeps the frame its first box was drawn on', () {
    final draft = DepthLockRegionDraftNotifier()
      ..commit(const Rect.fromLTWH(10, 10, 80, 80), frameCapturedAt: first)
      ..commit(const Rect.fromLTWH(200, 10, 60, 60), frameCapturedAt: later);

    expect(draft.state.step, DepthLockRegionStep.ready);
    expect(draft.state.frameCapturedAt, first);
  });

  test('moving a box keeps the frame', () {
    final draft = DepthLockRegionDraftNotifier()
      ..commit(const Rect.fromLTWH(10, 10, 80, 80), frameCapturedAt: first)
      ..replace(
          DepthLockRectKind.structure, const Rect.fromLTWH(12, 12, 80, 80));
    expect(draft.state.frameCapturedAt, first);
  });

  test('starting over forgets the frame', () {
    final draft = DepthLockRegionDraftNotifier()
      ..commit(const Rect.fromLTWH(10, 10, 80, 80), frameCapturedAt: first)
      ..undo()
      ..commit(const Rect.fromLTWH(10, 10, 80, 80), frameCapturedAt: later);
    expect(draft.state.frameCapturedAt, later);
  });
}
