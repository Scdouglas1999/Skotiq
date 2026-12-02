/// Bodies of the live-stacking routes (`StackingApi`) both ends share: the
/// stacking settings as the routes carry them, and the host's stack status.
library;

import '../wire/json_fields.dart';

/// The live-stack settings as words and numbers: the engine's (star matching,
/// rejection, sensor mode, Bayer pattern, demosaic) and the feeder's (one
/// stack per filter, auto-feed, the HFR and star-count gates, null when off).
/// `sensorMode` is `mono`, `osc` or `auto`; `demosaicQuality` is `bilinear`,
/// `vng` or `superpixel`; `bayerPattern` is absent when the frame's own
/// pattern is used.
class LiveStackConfigWire {
  const LiveStackConfigWire({
    required this.sigmaClipEnabled,
    required this.sigmaClipThreshold,
    required this.maxMatchStars,
    required this.matchRadiusPx,
    required this.matchFluxTolerance,
    required this.minMatchedPairs,
    required this.maxAlignmentResidualPx,
    required this.starDetectionSigma,
    required this.starDetectionMinSnr,
    required this.sensorMode,
    required this.bayerPattern,
    required this.demosaicQuality,
    required this.separateByFilter,
    required this.autoFeedEnabled,
    required this.maxHfrPx,
    required this.minStarCount,
  });

  final bool sigmaClipEnabled;
  final double sigmaClipThreshold;
  final int maxMatchStars;
  final double matchRadiusPx;
  final double matchFluxTolerance;
  final int minMatchedPairs;
  final double maxAlignmentResidualPx;
  final double starDetectionSigma;
  final double starDetectionMinSnr;
  final String sensorMode;
  final String? bayerPattern;
  final String demosaicQuality;
  final bool separateByFilter;
  final bool autoFeedEnabled;
  final double? maxHfrPx;
  final int? minStarCount;

  Map<String, Object?> toJson() => {
    'sigmaClipEnabled': sigmaClipEnabled,
    'sigmaClipThreshold': sigmaClipThreshold,
    'maxMatchStars': maxMatchStars,
    'matchRadiusPx': matchRadiusPx,
    'matchFluxTolerance': matchFluxTolerance,
    'minMatchedPairs': minMatchedPairs,
    'maxAlignmentResidualPx': maxAlignmentResidualPx,
    'starDetectionSigma': starDetectionSigma,
    'starDetectionMinSnr': starDetectionMinSnr,
    'sensorMode': sensorMode,
    'bayerPattern': ?bayerPattern,
    'demosaicQuality': demosaicQuality,
    'separateByFilter': separateByFilter,
    'autoFeedEnabled': autoFeedEnabled,
    'maxHfrPx': maxHfrPx,
    'minStarCount': minStarCount,
  };

  factory LiveStackConfigWire.fromJson(Map<String, dynamic> json) {
    const row = 'live stack config';
    return LiveStackConfigWire(
      sigmaClipEnabled: requiredBool(json, 'sigmaClipEnabled', row),
      sigmaClipThreshold: requiredDouble(json, 'sigmaClipThreshold', row),
      maxMatchStars: requiredInt(json, 'maxMatchStars', row, min: 0),
      matchRadiusPx: requiredDouble(json, 'matchRadiusPx', row),
      matchFluxTolerance: requiredDouble(json, 'matchFluxTolerance', row),
      minMatchedPairs: requiredInt(json, 'minMatchedPairs', row, min: 0),
      maxAlignmentResidualPx: requiredDouble(
        json,
        'maxAlignmentResidualPx',
        row,
      ),
      starDetectionSigma: requiredDouble(json, 'starDetectionSigma', row),
      starDetectionMinSnr: requiredDouble(json, 'starDetectionMinSnr', row),
      sensorMode: requiredString(json, 'sensorMode', row),
      bayerPattern: optionalString(json, 'bayerPattern', row),
      demosaicQuality: requiredString(json, 'demosaicQuality', row),
      separateByFilter: requiredBool(json, 'separateByFilter', row),
      autoFeedEnabled: requiredBool(json, 'autoFeedEnabled', row),
      maxHfrPx: optionalDouble(json, 'maxHfrPx', row),
      minStarCount: optionalInt(json, 'minStarCount', row, min: 0),
    );
  }
}

/// `GET /api/stacking/status`: whether a stack runs, its frame count, whether
/// it is armed for the next frame or started, and the settings the host
/// stacks with, so a linked client shows the host's settings, not its own.
class LiveStackStatusBody {
  const LiveStackStatusBody({
    required this.active,
    required this.frameCount,
    required this.armed,
    required this.started,
    required this.config,
  });

  final bool active;
  final int frameCount;
  final bool armed;
  final bool started;
  final LiveStackConfigWire config;

  Map<String, Object?> toJson() => {
    'active': active,
    'frameCount': frameCount,
    'armed': armed,
    'started': started,
    'config': config.toJson(),
  };

  factory LiveStackStatusBody.fromJson(Map<String, dynamic> json) {
    const row = 'GET /api/stacking/status';
    final config = json['config'];
    if (config is! Map<String, dynamic>) {
      throw const FormatException('$row.config must be an object');
    }
    return LiveStackStatusBody(
      active: requiredBool(json, 'active', row),
      frameCount: requiredInt(json, 'frameCount', row, min: 0),
      armed: requiredBool(json, 'armed', row),
      started: requiredBool(json, 'started', row),
      config: LiveStackConfigWire.fromJson(config),
    );
  }
}
