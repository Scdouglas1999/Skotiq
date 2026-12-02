// ignore_for_file: unused_element

part of '../imaging_service.dart';

extension _ImagingServiceQualityProcessing on ImagingService {
  /// Image quality score (0-100) from [computeFrameQualityScore], the score
  /// the sequencer's frame path also records.
  double _calculateQualityScore({
    required double? hfr,
    required int? starCount,
    required double mean,
    required double stdDev,
  }) {
    final score = computeFrameQualityScore(
      hfr: hfr,
      starCount: starCount,
      mean: mean,
      stdDev: stdDev,
    );
    // This path returns a non-null double; an unmeasurable frame scores 0.0.
    return score.isNaN ? 0.0 : score;
  }
}
