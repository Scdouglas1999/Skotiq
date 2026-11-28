// A plan whose root is its target header (as a plan loaded over REST can be)
// has that one target, and its steps run under it.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/data/plan/night_plan_inputs.dart';
import 'package:skotiq_core/models.dart';

void main() {
  Sequence plan({required bool targetIsRoot}) {
    final smart = SmartExposureNode(
      id: 'expose',
      parentId: 'm1',
      plans: const [FilterPlan(filterName: 'R', count: 20, durationSecs: 10)],
    );
    final target = TargetHeaderNode(
      id: 'm1',
      parentId: targetIsRoot ? null : 'root',
      targetName: 'M1',
      raHours: 5.5755,
      decDegrees: 22.0145,
      childIds: const ['expose'],
    );
    final root = InstructionSetNode(id: 'root', childIds: const ['m1']);
    return Sequence.create(
      name: 'AF hold M1',
      rootNodeId: targetIsRoot ? 'm1' : 'root',
      nodes: {
        if (!targetIsRoot) root.id: root,
        target.id: target,
        smart.id: smart,
      },
    );
  }

  for (final targetIsRoot in [true, false]) {
    test('the plan has its one target (target is root: $targetIsRoot)', () {
      final tree = buildNightPlanTree(plan(targetIsRoot: targetIsRoot));

      expect(tree.targets.map((t) => t.targetName), ['M1']);
      expect(tree.steps.map((s) => s.node.id), ['expose']);
      expect(tree.steps.single.targetId, 'm1');
      expect(tree.steps.single.depth, targetIsRoot ? 0 : 1);
    });
  }
}
