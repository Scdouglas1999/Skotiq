import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge show PierSide;
import 'package:skotiq_bridge/events.dart' show FlipReport;
import 'package:skotiq_core/models.dart';

import '../harness/fixture.dart';

void main() {
  test('reads every flip report the native executor sends', () {
    const reports = [
      FlipReport.starting(
        targetName: 'M31',
        fromPierSide: bridge.PierSide.east,
        hourAngle: 0.25,
      ),
      FlipReport.stepStarted(
        step: 'PlateSolvingAndCentering',
        stepIndex: 5,
        totalSteps: 9,
      ),
      FlipReport.stepCompleted(step: 'Settling', durationSecs: 12.5),
      FlipReport.stepFailed(step: 'SlewingToTarget', error: 'slew timed out'),
      FlipReport.progress(percent: 40),
      FlipReport.retryScheduled(attempt: 1, maxAttempts: 3, delaySecs: 60),
      FlipReport.completed(
        newPierSide: bridge.PierSide.west,
        durationSecs: 185,
      ),
      FlipReport.failed(
        error: 'pier side did not change',
        actionTaken: 'parked',
      ),
      FlipReport.aborted(reason: 'run stopped'),
    ];
    expect(reports.map(MeridianFlipEvent.fromReport).toList(), [
      const MeridianFlipStarting(targetName: 'M31'),
      const MeridianFlipStepStarted(
        step: FlipStep.plateSolvingAndCentering,
        stepIndex: 5,
        totalSteps: 9,
      ),
      const MeridianFlipStepCompleted(step: FlipStep.settling),
      const MeridianFlipStepFailed(
        step: FlipStep.slewingToTarget,
        error: 'slew timed out',
      ),
      const MeridianFlipProgress(percent: 40),
      const MeridianFlipRetryScheduled(
        attempt: 1,
        maxAttempts: 3,
        delaySecs: 60,
      ),
      const MeridianFlipCompleted(durationSecs: 185),
      const MeridianFlipFailed(
        error: 'pier side did not change',
        actionTaken: 'parked',
      ),
      const MeridianFlipAborted(reason: 'run stopped'),
    ]);
  });

  test('a step this build has no name for still reads as a step', () {
    expect(
      MeridianFlipEvent.fromReport(
        const FlipReport.stepStarted(
          step: 'Levitating',
          stepIndex: 0,
          totalSteps: 9,
        ),
      ),
      const MeridianFlipStepStarted(stepIndex: 0, totalSteps: 9),
    );
  });

  // One table of step words for the app and the native flip executor, whose
  // `flip_step_words_match_the_app` reads the same file.
  test('every step the native executor sends has its one word', () {
    final words =
        (fixture('wire_words/flip_step_words.json') as Map<String, dynamic>)
            .cast<String, String>();
    for (final MapEntry(key: native, value: word) in words.entries) {
      expect(flipStepFromNativeName(native)?.displayName, word, reason: native);
    }
    expect(
      FlipStep.values.map((step) => step.displayName).toSet(),
      words.values.toSet(),
      reason: 'a step no host sends has no word',
    );
  });
}
