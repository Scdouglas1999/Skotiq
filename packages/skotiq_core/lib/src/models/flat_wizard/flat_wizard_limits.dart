/// The values the Flat Wizard's fields take.
abstract final class FlatWizardLimits {
  /// The mean a flat aims for, as a percent of the camera's full well.
  static const ({double min, double max}) histogramTargetPercent = (
    min: 10,
    max: 90,
  );
  static const ({double min, double max}) tolerancePercent = (min: 1, max: 25);

  /// Flats per filter, for every filter or one filter's own count.
  static const int minFrameCount = 1;
  static const int maxFrameCount = 999;

  /// Test exposures the wizard takes to find a filter's exposure.
  static const int minFindAttempts = 1;
  static const int maxFindAttempts = 100;
}
