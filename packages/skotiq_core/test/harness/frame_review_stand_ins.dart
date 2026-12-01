import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame;
import 'package:skotiq_core/backend.dart' show FrameReview, FrameReviewWire;

import 'fixture.dart';

/// The sequencer's review as `test_fixtures/frame_review/cases.json` pins
/// it: each frame is answered with the reason the native grader gave for the
/// same limits and metrics. A pair the fixture lacks fails the test.
class PinnedFrameReview implements FrameReview {
  /// Every review asked of it, in order.
  final List<({ApiReviewLimits limits, Map<int, ApiReviewedFrame> frames})>
  calls = [];

  @override
  Future<Map<int, String>> reviewFrames({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  }) async {
    calls.add((limits: limits, frames: frames));
    final wire = FrameReviewWire.request(limits: limits, frames: frames);
    final wireLimits = _present(wire['limits']! as Map<String, Object?>);
    final rejections = <int, String>{};
    for (final frame
        in (wire['frames']! as List).cast<Map<String, Object?>>()) {
      final id = frame['id']! as int;
      final metrics = _present(frame)..remove('id');
      final reason = pinnedReviewReason(wireLimits, metrics);
      if (reason != null) rejections[id] = reason;
    }
    return rejections;
  }
}

/// The reason the native grader gave for [limits] and [frame] (wire keys,
/// absent values left out), from the fixture.
String? pinnedReviewReason(
  Map<String, Object?> limits,
  Map<String, Object?> frame,
) {
  for (final c in pinnedReviewCases) {
    if (_same(c.limits, limits) && _same(c.frame, frame)) return c.reason;
  }
  throw StateError(
    'frame_review/cases.json has no case for limits $limits and frame '
    '$frame; add it there and regenerate',
  );
}

/// The fixture's cases.
final List<
  ({Map<String, Object?> limits, Map<String, Object?> frame, String? reason})
>
pinnedReviewCases = [
  for (final c
      in (fixture('frame_review/cases.json')! as List)
          .cast<Map<String, Object?>>())
    (
      limits: (c['limits']! as Map).cast<String, Object?>(),
      frame: (c['frame']! as Map).cast<String, Object?>(),
      reason: c['reason'] as String?,
    ),
];

/// A review that answers with [reasonFor] for each frame, for a test whose
/// limits come from a dragged slider.
class StandInFrameReview implements FrameReview {
  StandInFrameReview(this.reasonFor);

  final String? Function(ApiReviewLimits limits, ApiReviewedFrame frame)
  reasonFor;

  @override
  Future<Map<int, String>> reviewFrames({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  }) async => {
    for (final MapEntry(key: id, value: frame) in frames.entries)
      if (reasonFor(limits, frame) case final reason?) id: reason,
  };
}

Map<String, Object?> _present(Map<String, Object?> json) => {
  for (final MapEntry(:key, :value) in json.entries)
    if (value != null) key: value,
};

bool _same(Map<String, Object?> a, Map<String, Object?> b) =>
    a.length == b.length &&
    a.entries.every(
      (e) =>
          b.containsKey(e.key) &&
          (e.value is num && b[e.key] is num
              ? (e.value! as num) == (b[e.key]! as num)
              : e.value == b[e.key]),
    );
