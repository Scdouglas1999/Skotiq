import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';

NightEndRun _run(List<NightEndStep> delivers) => NightEndRun(
  id: 'n1',
  startedAt: DateTime(2026, 12, 6, 6),
  reason: 'dawn ended imaging',
  targets: [
    for (var i = 0; i < delivers.length; i++)
      NightEndTarget(target: 'T$i', deliver: delivers[i]),
  ],
);

void main() {
  group('the delivery step over every target', () {
    test('one target delivered and one still to go is not done', () {
      final step = _run(const [
        NightEndStep(NightEndStepState.done),
        NightEndStep(NightEndStepState.pending, 'Waiting for the build.'),
      ]).deliver;
      expect(step.state, NightEndStepState.pending);
      expect(step.detail, 'Waiting for the build.');
    });

    test('one target delivered and one waiting is waiting', () {
      expect(
        _run(const [
          NightEndStep(NightEndStepState.done),
          NightEndStep(NightEndStepState.waiting),
        ]).deliver.state,
        NightEndStepState.waiting,
      );
    });

    test('waiting beside skipped is waiting', () {
      expect(
        _run(const [
          NightEndStep(NightEndStepState.waiting),
          NightEndStep(NightEndStepState.skipped, 'Delivery is off.'),
        ]).deliver.state,
        NightEndStepState.waiting,
      );
    });

    test('a failure keeps its reason', () {
      final step = _run(const [
        NightEndStep(NightEndStepState.done),
        NightEndStep(NightEndStepState.failed, 'The folder is gone.'),
      ]).deliver;
      expect(step.state, NightEndStepState.failed);
      expect(step.detail, 'The folder is gone.');
    });

    test('a failure outranks a target still to go', () {
      final step = _run(const [
        NightEndStep(NightEndStepState.pending),
        NightEndStep(NightEndStepState.failed, 'The folder is gone.'),
      ]).deliver;
      expect(step.state, NightEndStepState.failed);
      expect(step.detail, 'The folder is gone.');
    });

    test('every target delivered is done', () {
      expect(
        _run(const [
          NightEndStep(NightEndStepState.done),
          NightEndStep(NightEndStepState.done),
        ]).deliver.state,
        NightEndStepState.done,
      );
    });

    test('nothing built is skipped', () {
      expect(_run(const []).deliver.state, NightEndStepState.skipped);
    });
  });
}
