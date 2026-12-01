import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  CheckpointInfo info({
    String? ended,
    bool canResume = true,
    int frames = 5,
    DateTime? saved,
    int ageSeconds = 60,
  }) => CheckpointInfo(
    sequenceName: 'QA M45 pair',
    timestamp: saved ?? DateTime.utc(2026, 11, 1, 16),
    completedExposures: frames,
    completedIntegrationSecs: frames * 10.0,
    canResume: canResume,
    ageSeconds: ageSeconds,
    ended: ended,
  );

  test('only a checkpoint that can be resumed is a run to continue', () {
    expect(ContinuableRun.of(info()), isNotNull);
    expect(ContinuableRun.of(info(ended: 'stopped')), isNotNull);
    expect(ContinuableRun.of(info(canResume: false)), isNull);
    expect(ContinuableRun.of(null), isNull);
  });

  test('only a run the app died under is offered at launch', () {
    final now = DateTime.utc(2026, 11, 1, 18);
    bool offers(CheckpointInfo i) =>
        ContinuableRun(i).offersRecoveryAtLaunch(now: now);
    expect(offers(info()), isTrue);
    expect(offers(info(ended: 'stopped')), isFalse);
    expect(offers(info(ended: 'failed')), isFalse);
    expect(offers(info(ended: 'ended_early')), isFalse);
  });

  test('a stale or empty checkpoint is not offered at launch', () {
    final now = DateTime.utc(2026, 11, 8, 21);
    final lastNight = DateTime.utc(2026, 11, 8, 6);
    bool offers(CheckpointInfo i) =>
        ContinuableRun(i).offersRecoveryAtLaunch(now: now);
    expect(offers(info(saved: lastNight)), isTrue);
    expect(offers(info(frames: 0, saved: lastNight)), isFalse);
    expect(offers(info(saved: now.subtract(const Duration(days: 8)))), isFalse);
  });

  test('the age comes from the save time, not from an age the host cached', () {
    final run = ContinuableRun(
      info(saved: DateTime.utc(2026, 10, 31, 9, 27, 27), ageSeconds: 104402),
    );
    expect(
      run.ageSeconds(now: DateTime.utc(2026, 11, 1, 16, 16, 27)),
      30 * 3600 + 49 * 60,
    );
  });
}
