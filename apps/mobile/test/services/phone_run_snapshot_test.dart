// Every background surface of the phone (ongoing notification, Live Activity,
// watch complication, voice assistants) shows the run from one snapshot.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';
import 'package:skotiq_mobile/services/voice_control_service.dart';

void main() {
  const running = SequenceExecutionState.running;

  test('the target is the one the run reports, else the plan name', () {
    final plan = Sequence.create(name: 'M74 Plan');
    expect(
      PhoneRunSnapshot.of(
        running,
        const SequenceProgress(currentTarget: '  M74 '),
        plan: plan,
      ).target,
      'M74',
    );
    expect(
      PhoneRunSnapshot.of(
        running,
        const SequenceProgress(currentTarget: '  '),
        plan: plan,
      ).target,
      'M74 Plan',
    );
    expect(
      PhoneRunSnapshot.of(running, const SequenceProgress()).target,
      isNull,
    );
  });

  test('the voice status carries the run as the snapshot has it', () {
    final run = PhoneRunSnapshot.of(
      SequenceExecutionState.finalizing,
      const SequenceProgress(
        currentTarget: 'NGC 891',
        completedExposures: 12,
        totalExposures: 40,
        elapsedSecs: 61.4,
        estimatedRemainingSecs: 599.6,
        currentFilter: 'Ha ',
        currentNodeName: 'Lights',
      ),
      plan: Sequence.create(name: 'Tonight'),
    );
    final json = SequenceStatusSnapshot.of(run, updatedAtMillis: 5).toJson();
    expect(json, containsPair('targetName', 'NGC 891'));
    expect(json, containsPair('sequenceName', 'Tonight'));
    expect(json, containsPair('executionState', 'stopping'));
    expect(json, containsPair('framesCompleted', 12));
    expect(json, containsPair('framesTotal', 40));
    expect(json, containsPair('elapsedSeconds', 61));
    expect(json, containsPair('estimatedRemainingSeconds', 600));
    expect(json, containsPair('currentFilter', 'Ha'));
    expect(json, containsPair('currentNodeName', 'Lights'));
    expect(json, containsPair('updatedAtMillis', 5));
  });

  test('the provider follows the run record', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final seen = <PhoneRunSnapshot>[];
    container.listen(
      phoneRunSnapshotProvider,
      (_, next) => seen.add(next),
      fireImmediately: true,
    );
    container.read(runRecordProvider.notifier)
      ..setLifecycle(running)
      ..updateProgress(currentTarget: 'M31', completedExposures: 2);
    await Future<void>.delayed(Duration.zero);

    expect(seen.last.exec, running);
    expect(seen.last.target, 'M31');
    expect(seen.last.framesCompleted, 2);
  });
}
