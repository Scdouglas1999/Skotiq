// A container's length as the plan estimate (Builder chip, pre-flight, plan
// timer) and the tree rollup (tree rows, saved plan length) give it: one
// rule per container shape. A Parallel block runs its children at once
// (the native executor joins them), so it lasts as long as its longest child.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

const _estimator = SequenceTimeEstimator();

ExposureNode _exposure(String id, int count) =>
    ExposureNode(id: id, count: count, durationSecs: 60);

/// [container] holding a 5-frame and a 2-frame exposure, under a root.
Sequence _planOf(SequenceNode container, {LoopNode? loop}) {
  final a = _exposure('a', 5).copyWith(parentId: container.id);
  final b = _exposure('b', 2).copyWith(parentId: container.id);
  final root = InstructionSetNode(
    id: 'root',
    childIds: [loop?.id ?? container.id],
  );
  return Sequence.create(
    id: 'seq',
    name: 'Containers',
    rootNodeId: root.id,
    nodes: {
      root.id: root,
      if (loop != null)
        loop.id: loop.copyWith(parentId: root.id, childIds: [container.id]),
      container.id: container.copyWith(
        parentId: loop?.id ?? root.id,
        childIds: [a.id, b.id],
      ),
      a.id: a,
      b.id: b,
    },
  );
}

void main() {
  final start = DateTime.utc(2026, 11, 30, 22);
  final shapes = <String, Sequence>{
    'instruction set': _planOf(InstructionSetNode(id: 'box')),
    'parallel': _planOf(ParallelNode(id: 'box')),
    'parallel inside a 3-pass loop': _planOf(
      ParallelNode(id: 'box'),
      loop: LoopNode(
        id: 'loop',
        conditionType: LoopConditionType.count,
        repeatCount: 3,
      ),
    ),
  };

  for (final MapEntry(key: name, value: plan) in shapes.entries) {
    test('the estimate and the rollup agree for a $name', () {
      final estimate = _estimator.estimateTotalDuration(plan, start);
      final rollup = sequenceRollupSecs(plan, now: start);
      expect(estimate.inSeconds, rollup.round());
    });
  }

  test('a parallel block lasts as long as its longest child', () {
    final plan = shapes['parallel']!;
    final rows = computeNodeRollups(plan, _estimator, now: start);
    expect(rows.durations['box'], rows.durations['a']);
    expect(_estimator.estimateTotalDuration(plan, start), rows.durations['a']);
  });
}
