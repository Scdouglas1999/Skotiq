import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame, NativeBridge, apiReviewFrames;

/// Where the Image Grader's review runs: the native sequencer in this
/// process, or the linked host's (a phone has no native library).
abstract interface class FrameReview {
  /// Why each of [frames] fails [limits], keyed by the frame's id; a frame
  /// that passes every limit is absent.
  Future<Map<int, String>> reviewFrames({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  });
}

/// The review in this process's native library.
final class NativeFrameReview implements FrameReview {
  const NativeFrameReview();

  @override
  Future<Map<int, String>> reviewFrames({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  }) => NativeBridge.run('review the frames', () {
    final ids = frames.keys.toList(growable: false);
    final reasons = apiReviewFrames(
      limits: limits,
      frames: [for (final id in ids) frames[id]!],
    );
    if (reasons.length != ids.length) {
      throw StateError(
        'the review answered ${reasons.length} frames for ${ids.length}',
      );
    }
    return {
      for (var i = 0; i < ids.length; i++)
        if (reasons[i] case final reason?) ids[i]: reason,
    };
  });
}

/// The JSON of `POST /api/science/frame-review`.
abstract final class FrameReviewWire {
  static Map<String, Object?> request({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  }) => {
    'limits': {
      'maxHfr': limits.maxHfr,
      'maxFwhm': limits.maxFwhm,
      'maxEccentricity': limits.maxEccentricity,
      'minStars': limits.minStars,
      'maxGuidingRmsTotal': limits.maxGuidingRmsTotal,
    },
    'frames': [
      for (final MapEntry(key: id, value: f) in frames.entries)
        {
          'id': id,
          'hfr': f.hfr,
          'fwhm': f.fwhm,
          'eccentricity': f.eccentricity,
          'starCount': f.starCount,
          'guidingRmsTotal': f.guidingRmsTotal,
        },
    ],
  };

  static ({ApiReviewLimits limits, Map<int, ApiReviewedFrame> frames})
  readRequest(Map<String, dynamic> json) {
    final limits = _map(json, 'limits');
    final frames = <int, ApiReviewedFrame>{};
    for (final f in _list(json, 'frames')) {
      final id = _int(f, 'id');
      if (frames.containsKey(id)) {
        throw FormatException('frame $id is listed twice');
      }
      frames[id] = ApiReviewedFrame(
        hfr: _optionalDouble(f, 'hfr'),
        fwhm: _optionalDouble(f, 'fwhm'),
        eccentricity: _optionalDouble(f, 'eccentricity'),
        starCount: _optionalInt(f, 'starCount'),
        guidingRmsTotal: _optionalDouble(f, 'guidingRmsTotal'),
      );
    }
    return (
      limits: ApiReviewLimits(
        maxHfr: _optionalDouble(limits, 'maxHfr'),
        maxFwhm: _optionalDouble(limits, 'maxFwhm'),
        maxEccentricity: _optionalDouble(limits, 'maxEccentricity'),
        minStars: _optionalInt(limits, 'minStars'),
        maxGuidingRmsTotal: _optionalDouble(limits, 'maxGuidingRmsTotal'),
      ),
      frames: frames,
    );
  }

  static Map<String, Object?> response(Map<int, String> rejections) => {
    'rejections': [
      for (final MapEntry(key: id, value: reason) in rejections.entries)
        {'id': id, 'reason': reason},
    ],
  };

  static Map<int, String> readResponse(Map<String, dynamic> json) => {
    for (final r in _list(json, 'rejections'))
      _int(r, 'id'): switch (r['reason']) {
        final String reason => reason,
        _ => throw const FormatException('"reason" must be text'),
      },
  };

  static double? _optionalDouble(Map<String, dynamic> json, String key) =>
      switch (json[key]) {
        null => null,
        final num n => n.toDouble(),
        _ => throw FormatException('"$key" must be a number'),
      };

  static int? _optionalInt(Map<String, dynamic> json, String key) =>
      switch (json[key]) {
        null => null,
        final int n => n,
        _ => throw FormatException('"$key" must be a whole number'),
      };

  static int _int(Map<String, dynamic> json, String key) =>
      _optionalInt(json, key) ??
      (throw FormatException('"$key" must be a whole number'));

  static Map<String, dynamic> _map(Map<String, dynamic> json, String key) =>
      switch (json[key]) {
        final Map<String, dynamic> map => map,
        _ => throw FormatException('"$key" must be an object'),
      };

  static List<Map<String, dynamic>> _list(
    Map<String, dynamic> json,
    String key,
  ) => switch (json[key]) {
    final List<dynamic> list => [
      for (final item in list)
        if (item is Map<String, dynamic>)
          item
        else
          throw FormatException('"$key" must list objects'),
    ],
    _ => throw FormatException('"$key" must be a list'),
  };
}
