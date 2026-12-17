/// Bodies of the live-stacking routes (`StackingApi`) both ends share: the
/// stacking settings as the routes carry them, and the host's stack status.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// A requested slot. The literal "Unfiltered" names a real slot, while the
/// blank or dash selection lets the engine choose the active one.
String? explicitLiveStackFilterKey(String? raw) {
  final trimmed = raw?.trim();
  return trimmed == null || trimmed.isEmpty || trimmed == '—' ? null : trimmed;
}

/// [raw] as a named slot (a `filterKey` field or path segment); blank, the
/// dash or more than 128 characters is refused.
String requireLiveStackSlot(String raw) {
  final key = explicitLiveStackFilterKey(raw);
  if (key == null || key.length > 128) {
    throw BadRequestError(
      field: 'filterKey',
      expected: 'a filter name of 1 to 128 characters',
      message: 'Choose a named filter slot.',
    );
  }
  return key;
}

/// Display resolution bounds shared by the host and its linked viewers.
const defaultLiveStackColorDimension = 1536;
const maxLiveStackColorDimension = 2048;

/// `StackingApi.reset` / `StackingApi.stop` (and the start body's slot): a
/// named [filterKey] acts on that slot only; absent, blank or the dash acts
/// on the whole stack.
class LiveStackSlotRequest {
  const LiveStackSlotRequest({this.filterKey});

  final String? filterKey;

  Map<String, Object?> toJson() => {'filterKey': ?filterKey};

  factory LiveStackSlotRequest.fromBody(RequestBody body) =>
      LiveStackSlotRequest(
        filterKey: explicitLiveStackFilterKey(
          body.optionalString('filterKey', maxLength: 128),
        ),
      );
}

/// `StackingApi.saveMaster`: the slot to save, the active one when absent.
/// A sent [filterKey] must name a slot.
class LiveStackSaveMasterRequest {
  const LiveStackSaveMasterRequest({this.filterKey});

  final String? filterKey;

  Map<String, Object?> toJson() => {'filterKey': ?filterKey};

  factory LiveStackSaveMasterRequest.fromBody(RequestBody body) {
    if (body.json['filterKey'] == null) {
      return const LiveStackSaveMasterRequest();
    }
    return LiveStackSaveMasterRequest(
      filterKey: requireLiveStackSlot(body.requireString('filterKey')),
    );
  }
}

/// `StackingApi.preview` / `StackingApi.previewFilter` query words. Without
/// [full] the host bins the stack by a whole factor until neither side
/// exceeds [maxDimension] (default [defaultLiveStackColorDimension], at most
/// [maxLiveStackColorDimension]) and says the factor in [binningHeader].
abstract final class LiveStackPreviewQuery {
  /// `full=true`: every stack pixel, as large as the stack is.
  static const full = 'full';

  /// `maxDimension=<px>`: the longest side of a binned preview.
  static const maxDimension = 'maxDimension';

  /// Response header: stack pixels per preview pixel along each side, 1 for
  /// the full stack. Origin and reference sizes stay in stack pixels.
  static const binningHeader = 'x-stack-binning';
}

/// `StackingApi.addFrame`: one frame on the host's disk, for the stack of
/// [filterKey] when one is named, else the stack that took the last frame.
class LiveStackAddFrameRequest {
  const LiveStackAddFrameRequest(this.imagePath, {this.filterKey});

  final String imagePath;
  final String? filterKey;

  Map<String, Object?> toJson() => {
    'imagePath': imagePath,
    'filterKey': ?filterKey,
  };

  /// The path is trimmed and must not be blank. A blank or dash
  /// [filterKey] names no slot.
  factory LiveStackAddFrameRequest.fromBody(RequestBody body) {
    final imagePath = body.requireString('imagePath', maxLength: 4096).trim();
    if (imagePath.isEmpty) {
      throw BadRequestError(
        field: 'imagePath',
        expected: 'non-empty string',
        message: 'imagePath must not be blank',
      );
    }
    return LiveStackAddFrameRequest(
      imagePath,
      filterKey: explicitLiveStackFilterKey(
        body.optionalString('filterKey', maxLength: 128),
      ),
    );
  }
}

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
    this.maxAlignmentResidualHfr = 0.0,
    required this.starDetectionSigma,
    required this.starDetectionMinSnr,
    required this.sensorMode,
    required this.bayerPattern,
    required this.demosaicQuality,
    this.temporalFlatsEnabled = true,
    this.framing = 'intersection',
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

  /// The residual limit in multiples of the stars' HFR, where larger than
  /// [maxAlignmentResidualPx]; 0 is off.
  final double maxAlignmentResidualHfr;
  final double starDetectionSigma;
  final double starDetectionMinSnr;
  final String sensorMode;
  final String? bayerPattern;
  final String demosaicQuality;
  final bool temporalFlatsEnabled;
  final String framing;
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
    'maxAlignmentResidualHfr': maxAlignmentResidualHfr,
    'starDetectionSigma': starDetectionSigma,
    'starDetectionMinSnr': starDetectionMinSnr,
    'sensorMode': sensorMode,
    'bayerPattern': ?bayerPattern,
    'demosaicQuality': demosaicQuality,
    'temporalFlatsEnabled': temporalFlatsEnabled,
    'framing': framing,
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
      maxAlignmentResidualHfr:
          optionalDouble(json, 'maxAlignmentResidualHfr', row) ?? 0.0,
      starDetectionSigma: requiredDouble(json, 'starDetectionSigma', row),
      starDetectionMinSnr: requiredDouble(json, 'starDetectionMinSnr', row),
      sensorMode: requiredString(json, 'sensorMode', row),
      bayerPattern: optionalString(json, 'bayerPattern', row),
      demosaicQuality: requiredString(json, 'demosaicQuality', row),
      framing: optionalString(json, 'framing', row) ?? 'intersection',
      temporalFlatsEnabled: json.containsKey('temporalFlatsEnabled')
          ? requiredBool(json, 'temporalFlatsEnabled', row)
          : true,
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
