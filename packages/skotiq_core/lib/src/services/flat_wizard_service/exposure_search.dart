part of '../flat_wizard_service.dart';

/// What lights the flats while a filter's exposure is searched.
sealed class FlatSearchLight {
  const FlatSearchLight();
}

/// A light that holds still: a panel switched on by hand, a light box, a
/// screen.
class SteadyFlatLight extends FlatSearchLight {
  const SteadyFlatLight();
}

/// The twilight sky, which brightens or darkens while the search runs.
class TwilightFlatLight extends FlatSearchLight {
  final SkyBrightnessTracker tracker;

  /// The exposure this filter last needed, where the search starts.
  final double? historicalExposure;

  const TwilightFlatLight({required this.tracker, this.historicalExposure});
}

/// A flat panel the run drives: the exposure is held at [exposure] and the
/// panel's brightness is searched.
class DrivenPanelLight extends FlatSearchLight {
  final double exposure;
  final int maxBrightness;

  /// Where the brightness search starts; null starts at half.
  final int? startBrightness;
  final Future<void> Function(int brightness) setBrightness;

  const DrivenPanelLight({
    required this.exposure,
    required this.maxBrightness,
    required this.setBrightness,
    this.startBrightness,
  });
}

/// One test exposure of a search. [brightness] is set when a panel is driven,
/// [status] when the twilight sky is followed.
class FlatSearchProgress {
  final int iteration;
  final double exposure;
  final double adu;
  final int? brightness;
  final String? status;

  const FlatSearchProgress({
    required this.iteration,
    required this.exposure,
    required this.adu,
    this.brightness,
    this.status,
  });
}

extension FlatExposureSearch on FlatWizardService {
  /// Find [filter]'s flat exposure at [targetAdu] under [light], with the
  /// camera settings in [config].
  Future<FlatResult> searchExposure({
    required String deviceId,
    required String filter,
    required FlatCaptureConfig config,
    required double targetAdu,
    required double tolerance,
    required double minExposure,
    required double maxExposure,
    required FlatSearchLight light,
    required FlatCancelToken cancelToken,
    required void Function(FlatSearchProgress progress) onProgress,
  }) => switch (light) {
    DrivenPanelLight() => calibrateFilterWithPanel(
      deviceId: deviceId,
      filter: filter,
      gain: config.gain,
      offset: config.offset,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      panelExposure: light.exposure,
      maxBrightness: light.maxBrightness,
      startBrightness: light.startBrightness,
      setBrightness: light.setBrightness,
      binX: config.binX,
      binY: config.binY,
      cancelToken: cancelToken,
      onProgress: (iteration, exposure, adu, brightness) => onProgress(
        FlatSearchProgress(
          iteration: iteration,
          exposure: exposure,
          adu: adu,
          brightness: brightness,
        ),
      ),
    ),
    TwilightFlatLight() => calibrateFilterWithRateTracking(
      deviceId: deviceId,
      filter: filter,
      gain: config.gain,
      offset: config.offset,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      binX: config.binX,
      binY: config.binY,
      brightnessTracker: light.tracker,
      historicalExposure: light.historicalExposure,
      cancelToken: cancelToken,
      onProgress: (iteration, exposure, adu, status) => onProgress(
        FlatSearchProgress(
          iteration: iteration,
          exposure: exposure,
          adu: adu,
          status: status,
        ),
      ),
    ),
    SteadyFlatLight() => calibrateFilter(
      deviceId: deviceId,
      filter: filter,
      gain: config.gain,
      offset: config.offset,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      binX: config.binX,
      binY: config.binY,
      cancelToken: cancelToken,
      onProgress: (iteration, exposure, adu) => onProgress(
        FlatSearchProgress(iteration: iteration, exposure: exposure, adu: adu),
      ),
    ),
  };
}
