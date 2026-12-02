/// The values an exposure's fields take, in every editor that sets them: the
/// inspector, the inline popover and a Smart Exposure plan. A limit changed
/// here is changed in all of them.
abstract final class ExposureFieldLimits {
  static const ({double min, double max}) durationSecs = (
    min: 0.001,
    max: 3600,
  );

  /// Frames an exposure step takes. A Smart Exposure plan may hold zero, which
  /// leaves its filter out.
  static const ({int min, int max}) frameCount = (min: 1, max: 9999);

  static const ({int min, int max}) gain = (min: 0, max: 1000);
  static const ({int min, int max}) offset = (min: 0, max: 1000);

  /// Frames between dithers; zero dithers never.
  static const ({int min, int max}) ditherEvery = (min: 0, max: 100);
}

/// The values the other step fields take, in every editor that sets them:
/// the inspector and the inline popover. Each range is wide enough for every
/// value an editor wrote before the editors shared it, so opening a saved
/// sequence never clamps one of its steps.
abstract final class NodeFieldLimits {
  static const ({double min, double max}) coolTargetC = (min: -50, max: 30);

  static const ({int min, int max}) loopRepeatCount = (min: 1, max: 9999);

  static const ({double min, double max}) delaySecs = (min: 0, max: 86400);

  static const ({double min, double max}) ditherPixels = (min: 0, max: 50);

  /// Settle limits of a Dither step and of a Start Guiding step, which write
  /// the same dither defaults.
  static const ({double min, double max}) settlePixels = (min: 0.1, max: 10);
  static const ({double min, double max}) settleSecs = (min: 1, max: 120);
  static const ({double min, double max}) settleTimeoutSecs = (
    min: 10,
    max: 300,
  );
  static const ({double min, double max}) adaptiveTargetSnr = (
    min: 1,
    max: 1000,
  );
  static const ({double min, double max}) adaptiveReferenceSkyMag = (
    min: 14,
    max: 24,
  );
  static const ({double min, double max}) adaptiveExposureSecs = (
    min: 0.001,
    max: 7200,
  );

  /// The side of a grid dither pattern.
  static const ({double min, double max}) ditherGridSize = (min: 2, max: 9);
  static const ({double min, double max}) coolDurationMins = (min: 1, max: 60);
  static const ({double min, double max}) warmRatePerMin = (min: 0.5, max: 10);
  static const ({double min, double max}) warmTargetC = (min: 0, max: 35);

  /// An altitude a loop, condition or recovery step stops or acts at.
  static const ({double min, double max}) altitudeDeg = (min: 0, max: 90);
  static const ({double min, double max}) loopIntegrationMins = (
    min: 1,
    max: 1440,
  );
  static const ({double min, double max}) guideRmsArcsec = (min: 0.1, max: 10);
  static const ({double min, double max}) hfrPixels = (min: 0.5, max: 20);
  static const ({double min, double max}) parallelRequiredSuccesses = (
    min: 1,
    max: 10,
  );
  static const ({double min, double max}) recoveryMaxRetries = (
    min: 1,
    max: 10,
  );
  static const ({double min, double max}) recoveryHfrPixels = (min: 1, max: 20);

  /// A Run Script step; unset runs with [nativeScriptTimeoutSecs].
  static const ({double min, double max}) scriptTimeoutSecs = (
    min: 1,
    max: 3600,
  );

  /// How long Open Cover and Close Cover wait for the cover.
  static const ({double min, double max}) coverTimeoutSecs = (min: 5, max: 300);
  static const ({double min, double max}) calibratorBrightness = (
    min: 0,
    max: 255,
  );

  /// How long Calibrator On and Off wait for the panel.
  static const ({double min, double max}) calibratorTimeoutSecs = (
    min: 5,
    max: 120,
  );
  static const ({double min, double max}) flipMinutesPastMeridian = (
    min: 0,
    max: 60,
  );
  static const ({double min, double max}) flipMinutesBeforeLimit = (
    min: 1,
    max: 60,
  );
  static const ({double min, double max}) flipHourAngleHours = (min: 0, max: 6);
  static const ({double min, double max}) flipSettleSecs = (min: 0, max: 120);
  static const ({double min, double max}) flipMaxRetries = (min: 0, max: 10);

  /// The exposure of a plate-solve frame: centering, autofocus and polar alignment.
  static const ({double min, double max}) solveExposureSecs = (
    min: 0.5,
    max: 30,
  );
  static const ({double min, double max}) polarBinning = (min: 1, max: 4);
  static const ({double min, double max}) polarStartAltitudeDeg = (
    min: 20,
    max: 80,
  );
  static const ({double min, double max}) polarRotationStepDeg = (
    min: 10,
    max: 45,
  );
  static const ({double min, double max}) polarGain = (min: 0, max: 1000);
  static const ({double min, double max}) polarOffset = (min: 0, max: 1000);

  /// Custom coordinates of a slew or center step.
  static const ({double min, double max}) raHours = (min: 0, max: 24);
  static const ({double min, double max}) decDeg = (min: -90, max: 90);
  static const ({double min, double max}) centerMaxAttempts = (min: 1, max: 20);
  static const ({double min, double max}) autofocusMaxDurationSecs = (
    min: 30,
    max: 3600,
  );
  static const ({double min, double max}) autofocusStepSize = (
    min: 1,
    max: 1000,
  );
  static const ({double min, double max}) autofocusStepsOut = (min: 3, max: 15);
  static const ({double min, double max}) autofocusExposuresPerPoint = (
    min: 1,
    max: 10,
  );
  static const ({double min, double max}) rotatorAngleDeg = (min: 0, max: 360);

  /// A Plugin step; zero runs with [nativePluginTimeoutSecs].
  static const ({double min, double max}) pluginTimeoutSecs = (
    min: 0,
    max: 7200,
  );

  /// A target's own fields: its coordinates are [raHours] and [decDeg], its
  /// altitude window [altitudeDeg].
  static const ({double min, double max}) targetRotationDeg = (
    min: 0,
    max: 360,
  );
  static const ({double min, double max}) targetPriority = (min: 0, max: 100);
  static const ({double min, double max}) triggerPollIntervalSecs = (
    min: 5,
    max: 600,
  );

  /// The hour angle and altitude a target's start and stop triggers test.
  static const ({double min, double max}) triggerHourAngleHours = (
    min: -12,
    max: 12,
  );
  static const ({double min, double max}) triggerAltitudeDeg = (
    min: -90,
    max: 90,
  );

  /// A target's integration budget: its total, and each filter's share as
  /// hours or as a ratio.
  static const ({double min, double max}) budgetHours = (min: 0, max: 24);
  static const ({double min, double max}) budgetRatio = (min: 0, max: 100);

  static const ({double min, double max}) smartBatchSize = (min: 1, max: 999);

  /// A scheduler score, 0 to 100: the score to run, the conditions score
  /// that swaps targets, and each brightness tier's minimum.
  static const ({double min, double max}) schedulerScore = (min: 0, max: 100);

  /// A scheduler weight, 0 to 1.
  static const ({double min, double max}) schedulerWeight = (min: 0, max: 1);
  static const ({double min, double max}) schedulerRecomputeEveryExposures = (
    min: 0,
    max: 9999,
  );
  static const ({double min, double max}) moonSeparationDeg = (
    min: 0,
    max: 180,
  );
  static const ({double min, double max}) swapHysteresisSecs = (
    min: 0,
    max: 86400,
  );
  static const ({double min, double max}) conditionsScoreMaxAgeSecs = (
    min: 0,
    max: 86400,
  );

  /// The sky position angle of a framed or mosaic field.
  static const ({double min, double max}) framePositionAngleDeg = (
    min: -180,
    max: 180,
  );
}

/// The values the mosaic wizard's fields take. Its center is
/// [NodeFieldLimits.raHours] and [NodeFieldLimits.decDeg], its rotation
/// [NodeFieldLimits.framePositionAngleDeg].
abstract final class MosaicFieldLimits {
  static const ({int min, int max}) gridSize = (min: 1, max: 10);
  static const ({double min, double max}) overlapPercent = (min: 0, max: 50);
  static const ({double min, double max}) panelSizeArcmin = (min: 1, max: 360);
}
