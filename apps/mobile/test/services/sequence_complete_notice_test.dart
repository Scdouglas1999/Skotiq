// A finished run's notice names the target it was imaging, on every platform.
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_mobile/services/mobile_sequence_hooks.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';

void main() {
  test('the notice names the target, not the plan', () {
    final notice = sequenceCompleteNotice(
      const PhoneRunSnapshot(
        exec: SequenceExecutionState.completed,
        planName: 'M74 Plan',
        currentTarget: 'M74',
        framesCompleted: 42,
      ),
    );
    expect(notice.target, 'M74');
    expect(notice.frames, 42);
  });

  test('a plan with no target names the plan', () {
    final notice = sequenceCompleteNotice(
      const PhoneRunSnapshot(
        exec: SequenceExecutionState.completed,
        planName: 'Flats',
      ),
    );
    expect(notice.target, 'Flats');
  });
}
