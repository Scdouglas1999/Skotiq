import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

/// A Smart Exposure of [plans] alone in a sequence.
Sequence _smartExposure({required bool rotateFilters}) {
  final smart = SmartExposureNode(
    id: 'smart',
    parentId: 'root',
    rotateFilters: rotateFilters,
    plans: const [
      FilterPlan(filterName: 'L', count: 10, durationSecs: 60),
      FilterPlan(filterName: 'R', count: 10, durationSecs: 60),
    ],
  );
  final root = InstructionSetNode(id: 'root', childIds: [smart.id]);
  return Sequence.create(
    name: 'LR',
    rootNodeId: root.id,
    nodes: {root.id: root, smart.id: smart},
  );
}

void main() {
  test('a rotating Smart Exposure is timed with a filter change per frame, a '
      'draining one with one per filter', () {
    const overhead = SequenceOverheadConfig(
      filterChangeSecs: 10,
      downloadOverheadPerExposureSecs: 0,
    );
    const estimator = SequenceTimeEstimator(overhead: overhead);
    final now = DateTime.utc(2026, 11, 16, 2);
    final rotating = estimator.estimateTotalDuration(
      _smartExposure(rotateFilters: true),
      now,
    );
    final draining = estimator.estimateTotalDuration(
      _smartExposure(rotateFilters: false),
      now,
    );
    // 20 frames of 60 s either way.
    expect(rotating - draining, const Duration(seconds: (20 - 2) * 10));
  });

  test('a Smart Exposure is timed with the dithers the run makes', () {
    const overhead = SequenceOverheadConfig(
      ditherSecs: 100,
      filterChangeSecs: 0,
      downloadOverheadPerExposureSecs: 0,
    );
    const estimator = SequenceTimeEstimator(overhead: overhead);
    final smart = SmartExposureNode(
      id: 'smart',
      parentId: 'root',
      plans: const [
        FilterPlan(filterName: 'L', count: 4, durationSecs: 60, ditherEvery: 2),
        FilterPlan(filterName: 'R', count: 4, durationSecs: 60, ditherEvery: 2),
      ],
    );
    final root = InstructionSetNode(id: 'root', childIds: [smart.id]);
    final sequence = Sequence.create(
      name: 'LR',
      rootNodeId: root.id,
      nodes: {root.id: root, smart.id: smart},
    );
    // L dithers after its 2nd frame and, at the start of R, for its 4th; R
    // after the node's 6th; the 8th is the node's last frame and no dither
    // follows it.
    expect(
      estimator.estimateTotalDuration(sequence, DateTime.utc(2026, 11, 16, 2)),
      const Duration(seconds: 8 * 60 + 3 * 100),
    );
  });

  test('a Smart Exposure that dithers on filter change is timed with one '
      'dither per filter visit, a due cadence dither merged into it', () {
    const overhead = SequenceOverheadConfig(
      ditherSecs: 100,
      filterChangeSecs: 0,
      downloadOverheadPerExposureSecs: 0,
    );
    const estimator = SequenceTimeEstimator(overhead: overhead);
    final smart = SmartExposureNode(
      id: 'smart',
      parentId: 'root',
      ditherOnFilterChange: true,
      rotateFilters: false,
      plans: const [
        FilterPlan(filterName: 'L', count: 2, durationSecs: 60, ditherEvery: 2),
        FilterPlan(filterName: 'R', count: 2, durationSecs: 60),
      ],
    );
    final root = InstructionSetNode(id: 'root', childIds: [smart.id]);
    final sequence = Sequence.create(
      name: 'LR',
      rootNodeId: root.id,
      nodes: {root.id: root, smart.id: smart},
    );
    // One dither on reaching L, one on reaching R that also serves L's
    // cadence falling due on its last frame.
    expect(
      estimator.estimateTotalDuration(sequence, DateTime.utc(2026, 11, 16, 2)),
      const Duration(seconds: 4 * 60 + 2 * 100),
    );
  });
}
