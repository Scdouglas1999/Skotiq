// Each step field's range in core is no narrower than the range its editor
// allowed before the editors read it, so a saved sequence never clamps.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';

void main() {
  const editorRanges = <String, (({double min, double max}), double, double)>{
    'adaptiveTargetSnr': (NodeFieldLimits.adaptiveTargetSnr, 1, 1000),
    'adaptiveReferenceSkyMag': (
      NodeFieldLimits.adaptiveReferenceSkyMag,
      14,
      24,
    ),
    'adaptiveExposureSecs': (NodeFieldLimits.adaptiveExposureSecs, 0.001, 7200),
    'ditherGridSize': (NodeFieldLimits.ditherGridSize, 2, 9),
    'coolDurationMins': (NodeFieldLimits.coolDurationMins, 1, 60),
    'warmRatePerMin': (NodeFieldLimits.warmRatePerMin, 0.5, 10),
    'warmTargetC': (NodeFieldLimits.warmTargetC, 0, 35),
    'altitudeDeg': (NodeFieldLimits.altitudeDeg, 0, 90),
    'loopIntegrationMins': (NodeFieldLimits.loopIntegrationMins, 1, 1440),
    'guideRmsArcsec': (NodeFieldLimits.guideRmsArcsec, 0.1, 10),
    'hfrPixels': (NodeFieldLimits.hfrPixels, 0.5, 20),
    'parallelRequiredSuccesses': (
      NodeFieldLimits.parallelRequiredSuccesses,
      1,
      10,
    ),
    'recoveryMaxRetries': (NodeFieldLimits.recoveryMaxRetries, 1, 10),
    'recoveryHfrPixels': (NodeFieldLimits.recoveryHfrPixels, 1, 20),
    'scriptTimeoutSecs': (NodeFieldLimits.scriptTimeoutSecs, 1, 3600),
    'coverTimeoutSecs': (NodeFieldLimits.coverTimeoutSecs, 5, 300),
    'calibratorBrightness': (NodeFieldLimits.calibratorBrightness, 0, 255),
    'calibratorTimeoutSecs': (NodeFieldLimits.calibratorTimeoutSecs, 5, 120),
    'flipMinutesPastMeridian': (NodeFieldLimits.flipMinutesPastMeridian, 0, 60),
    'flipMinutesBeforeLimit': (NodeFieldLimits.flipMinutesBeforeLimit, 1, 60),
    'flipHourAngleHours': (NodeFieldLimits.flipHourAngleHours, 0, 6),
    'flipSettleSecs': (NodeFieldLimits.flipSettleSecs, 0, 120),
    'flipMaxRetries': (NodeFieldLimits.flipMaxRetries, 0, 10),
    'solveExposureSecs': (NodeFieldLimits.solveExposureSecs, 0.5, 30),
    'polarBinning': (NodeFieldLimits.polarBinning, 1, 4),
    'polarStartAltitudeDeg': (NodeFieldLimits.polarStartAltitudeDeg, 20, 80),
    'polarRotationStepDeg': (NodeFieldLimits.polarRotationStepDeg, 10, 45),
    'polarGain': (NodeFieldLimits.polarGain, 0, 1000),
    'polarOffset': (NodeFieldLimits.polarOffset, 0, 1000),
    'raHours': (NodeFieldLimits.raHours, 0, 24),
    'decDeg': (NodeFieldLimits.decDeg, -90, 90),
    'centerMaxAttempts': (NodeFieldLimits.centerMaxAttempts, 1, 20),
    'autofocusMaxDurationSecs': (
      NodeFieldLimits.autofocusMaxDurationSecs,
      30,
      3600,
    ),
    'autofocusStepSize': (NodeFieldLimits.autofocusStepSize, 1, 1000),
    'autofocusStepsOut': (NodeFieldLimits.autofocusStepsOut, 3, 15),
    'autofocusExposuresPerPoint': (
      NodeFieldLimits.autofocusExposuresPerPoint,
      1,
      10,
    ),
    'rotatorAngleDeg': (NodeFieldLimits.rotatorAngleDeg, 0, 360),
    'pluginTimeoutSecs': (NodeFieldLimits.pluginTimeoutSecs, 0, 7200),
    'targetRotationDeg': (NodeFieldLimits.targetRotationDeg, 0, 360),
    'targetPriority': (NodeFieldLimits.targetPriority, 0, 100),
    'triggerPollIntervalSecs': (
      NodeFieldLimits.triggerPollIntervalSecs,
      5,
      600,
    ),
    'triggerHourAngleHours': (NodeFieldLimits.triggerHourAngleHours, -12, 12),
    'triggerAltitudeDeg': (NodeFieldLimits.triggerAltitudeDeg, -90, 90),
    'budgetHours': (NodeFieldLimits.budgetHours, 0, 24),
    'budgetRatio': (NodeFieldLimits.budgetRatio, 0, 100),
    'smartBatchSize': (NodeFieldLimits.smartBatchSize, 1, 999),
    'schedulerScore': (NodeFieldLimits.schedulerScore, 0, 100),
    'schedulerWeight': (NodeFieldLimits.schedulerWeight, 0, 1),
    'schedulerRecomputeEveryExposures': (
      NodeFieldLimits.schedulerRecomputeEveryExposures,
      0,
      9999,
    ),
    'moonSeparationDeg': (NodeFieldLimits.moonSeparationDeg, 0, 180),
    'swapHysteresisSecs': (NodeFieldLimits.swapHysteresisSecs, 0, 86400),
    'conditionsScoreMaxAgeSecs': (
      NodeFieldLimits.conditionsScoreMaxAgeSecs,
      0,
      86400,
    ),
    'framePositionAngleDeg': (NodeFieldLimits.framePositionAngleDeg, -180, 180),
    'mosaicOverlapPercent': (MosaicFieldLimits.overlapPercent, 0, 50),
    'mosaicPanelSizeArcmin': (MosaicFieldLimits.panelSizeArcmin, 1, 360),
  };

  for (final MapEntry(key: field, value: (limit, min, max))
      in editorRanges.entries) {
    test('$field holds $min..$max', () {
      expect(limit.min, lessThanOrEqualTo(min));
      expect(limit.max, greaterThanOrEqualTo(max));
    });
  }
}
