import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/events.dart';
import 'package:skotiq_core/models.dart';

void main() {
  group('InstructionProgressDetail', () {
    const reports = <InstructionProgressDetail>[
      InstructionProgressDetail.generic(),
      InstructionProgressDetail.exposure(
        frame: 3,
        total: 12,
        durationSecs: 180,
      ),
      InstructionProgressDetail.filter(name: 'Ha', position: 4),
      InstructionProgressDetail.targetWaiting(
        target: 'M31',
        condition: 'altitude ≥ 30.0°',
        altitudeDeg: 12,
        floorDeg: 25,
      ),
      InstructionProgressDetail.flipHold(
        exposureSecs: 300,
        firesInSecs: 120,
        hourAngleHours: -0.05,
        thresholdMin: 5,
      ),
      InstructionProgressDetail.center(
        attempt: 2,
        maxAttempts: 3,
        lastSeparationArcsec: 41.5,
        solvedRaHours: 5.5,
        solvedDecDegrees: -5.25,
      ),
      InstructionProgressDetail.autofocus(
        step: 5,
        totalSteps: 9,
        currentHfr: 2.75,
        starCount: 41,
      ),
      InstructionProgressDetail.thermal(currentTempC: 3, targetTempC: -10),
      InstructionProgressDetail.meridianFlipRetry(
        failedAttempt: 2,
        maxAttempts: 4,
        retryInSecs: 60,
      ),
      InstructionProgressDetail.smartExposure(
        currentFilter: 'OIII',
        planIndex: 1,
        totalPlans: 3,
        frameInPlan: 7,
        totalFrames: 20,
      ),
      InstructionProgressDetail.exposureAdjusted(
        adaptedSecs: 302,
        nominalSecs: 300,
        skyBrightnessMag: 19.2,
        filter: 'L',
        reason: 'adapted',
        unchanged: false,
      ),
      InstructionProgressDetail.meridianFlip(eventJson: '{"Progress":{}}'),
      InstructionProgressDetail.frameAccepted(),
      InstructionProgressDetail.frameRejected(),
      InstructionProgressDetail.scheduler(),
      InstructionProgressDetail.integrationBudget(),
      InstructionProgressDetail.pluginNode(),
      InstructionProgressDetail.photometryFrame(),
      InstructionProgressDetail.photometryCadenceBroken(),
      InstructionProgressDetail.photometrySummary(),
    ];

    test('every report survives the wire as it was sent', () {
      for (final report in reports) {
        final wire = jsonDecode(
          jsonEncode(encodeInstructionProgressDetail(report)),
        );
        expect(
          decodeInstructionProgressDetail(wire as Map<String, Object?>),
          report,
        );
      }
    });

    test('a kind this build does not know is refused, not guessed', () {
      expect(
        () => decodeInstructionProgressDetail({'kind': 'NewFutureProgress'}),
        throwsFormatException,
      );
    });

    test('only the words about what holds a step are not readings', () {
      expect(
        [
          for (final report in reports)
            if (!report.isReading)
              encodeInstructionProgressDetail(report)['kind'],
        ],
        ['Generic', 'TargetWaiting', 'FlipHold'],
      );
    });

    test('a flip step report reads as the flip event it carries', () {
      final report = InstructionProgressDetail_MeridianFlip(
        eventJson: jsonEncode({
          'StepStarted': {
            'step': 'SlewingToTarget',
            'step_index': 2,
            'total_steps': 9,
          },
        }),
      );
      expect(
        report.flipEvent,
        const MeridianFlipStepStarted(
          step: FlipStep.slewingToTarget,
          stepIndex: 2,
          totalSteps: 9,
        ),
      );
      expect(
        const InstructionProgressDetail_MeridianFlip(
          eventJson: 'not json',
        ).flipEvent,
        isNull,
      );
    });

    test('an adjusted exposure reads its reason word', () {
      const report = InstructionProgressDetail_ExposureAdjusted(
        adaptedSecs: 302,
        nominalSecs: 300,
        reason: 'adapted',
        unchanged: false,
      );
      expect(report.adaptiveReason, AdaptiveExposureReason.adapted);
    });
  });
}
