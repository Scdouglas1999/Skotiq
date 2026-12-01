import 'dart:convert';

import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame;

import '../../backend/frame_review.dart';
import '../../database/database.dart' as db;

/// Thresholds for automatic or bulk frame rejection.
///
/// A `null` field means "do not grade on this dimension". The Image Grader
/// edits and saves them; [review] asks the sequencer's grader which frames
/// fail them.
class FrameGradeRules {
  final double? maxHfr;
  final double? maxFwhm;
  final double? maxEccentricity;
  final int? minStars;

  /// Largest total guide RMS a frame may have, guide-camera pixels: the unit
  /// `captured_images.guiding_rms_total` is recorded in. Stored under its
  /// old key.
  final double? maxGuidingRmsTotalPx;

  const FrameGradeRules({
    this.maxHfr,
    this.maxFwhm,
    this.maxEccentricity,
    this.minStars,
    this.maxGuidingRmsTotalPx,
  });

  bool get isEmpty =>
      maxHfr == null &&
      maxFwhm == null &&
      maxEccentricity == null &&
      minStars == null &&
      maxGuidingRmsTotalPx == null;

  /// Whether any rule is active. Convenience inverse of [isEmpty] so callers
  /// (e.g. the live per-sub badge) can cheaply skip grading work entirely when
  /// no thresholds are configured.
  bool get hasActiveRules => !isEmpty;

  FrameGradeRules copyWith({
    double? maxHfr,
    bool clearHfr = false,
    double? maxFwhm,
    bool clearFwhm = false,
    double? maxEccentricity,
    bool clearEccentricity = false,
    int? minStars,
    bool clearStars = false,
    double? maxGuidingRmsTotalPx,
    bool clearGuiding = false,
  }) {
    return FrameGradeRules(
      maxHfr: clearHfr ? null : (maxHfr ?? this.maxHfr),
      maxFwhm: clearFwhm ? null : (maxFwhm ?? this.maxFwhm),
      maxEccentricity: clearEccentricity
          ? null
          : (maxEccentricity ?? this.maxEccentricity),
      minStars: clearStars ? null : (minStars ?? this.minStars),
      maxGuidingRmsTotalPx: clearGuiding
          ? null
          : (maxGuidingRmsTotalPx ?? this.maxGuidingRmsTotalPx),
    );
  }

  /// Each of [frames] that fails these rules, keyed by its id, with the
  /// reason it is rejected with, as [review] (the sequencer's grader) words
  /// it.
  ///
  /// HFR, star count and guiding RMS are the row's; FWHM and eccentricity
  /// come from [psfMetrics] by frame id. A metric a frame lacks (or that is
  /// not a finite number) skips its rule; a measured star count of zero
  /// rejects the frame outright. With no rules nothing is rejected.
  Future<Map<int, String>> review(
    FrameReview review,
    List<db.DbCapturedImage> frames, {
    Map<int, ({double? fwhm, double? eccentricity})> psfMetrics = const {},
  }) async {
    if (isEmpty || frames.isEmpty) return const {};
    double? finite(double? v) => v != null && v.isFinite ? v : null;
    return review.reviewFrames(
      limits: ApiReviewLimits(
        maxHfr: maxHfr,
        maxFwhm: maxFwhm,
        maxEccentricity: maxEccentricity,
        minStars: minStars,
        maxGuidingRmsTotal: maxGuidingRmsTotalPx,
      ),
      frames: {
        for (final f in frames)
          f.id: ApiReviewedFrame(
            hfr: finite(f.hfr),
            fwhm: finite(psfMetrics[f.id]?.fwhm),
            eccentricity: finite(psfMetrics[f.id]?.eccentricity),
            starCount: f.starCount,
            guidingRmsTotal: finite(f.guidingRmsTotal),
          ),
      },
    );
  }

  Map<String, dynamic> toJson() => {
    if (maxHfr != null) 'maxHfr': maxHfr,
    if (maxFwhm != null) 'maxFwhm': maxFwhm,
    if (maxEccentricity != null) 'maxEccentricity': maxEccentricity,
    if (minStars != null) 'minStars': minStars,
    if (maxGuidingRmsTotalPx != null)
      'maxGuidingRmsTotalArcsec': maxGuidingRmsTotalPx,
  };

  static FrameGradeRules? fromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return FrameGradeRules(
        maxHfr: (map['maxHfr'] as num?)?.toDouble(),
        maxFwhm: (map['maxFwhm'] as num?)?.toDouble(),
        maxEccentricity: (map['maxEccentricity'] as num?)?.toDouble(),
        minStars: (map['minStars'] as num?)?.toInt(),
        maxGuidingRmsTotalPx: (map['maxGuidingRmsTotalArcsec'] as num?)
            ?.toDouble(),
      );
    } catch (_) {
      return null;
    }
  }

  String toJsonString() => jsonEncode(toJson());

  /// Suggest thresholds from session statistics (75th percentile for max
  /// metrics, 25th for min stars).
  static FrameGradeRules suggestFrom(List<db.DbCapturedImage> frames) {
    final hfrs =
        frames
            .map((f) => f.hfr)
            .whereType<double>()
            .where((v) => v.isFinite)
            .toList()
          ..sort();
    final stars = frames.map((f) => f.starCount).whereType<int>().toList()
      ..sort();
    final gd =
        frames
            .map((f) => f.guidingRmsTotal)
            .whereType<double>()
            .where((v) => v.isFinite)
            .toList()
          ..sort();

    double? p75d(List<double> xs) => xs.isEmpty
        ? null
        : xs[(xs.length * 0.75).floor().clamp(0, xs.length - 1)];
    int? p25i(List<int> xs) => xs.isEmpty
        ? null
        : xs[(xs.length * 0.25).floor().clamp(0, xs.length - 1)];

    return FrameGradeRules(
      maxHfr: p75d(hfrs),
      minStars: p25i(stars),
      maxGuidingRmsTotalPx: p75d(gd),
    );
  }
}
