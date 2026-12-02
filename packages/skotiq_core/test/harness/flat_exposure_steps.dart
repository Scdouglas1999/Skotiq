import 'dart:math' as math;

import 'package:skotiq_core/src/backend/flat_exposure_steps.dart';

/// A stand-in for the native flat search in tests that run without the
/// native library. It takes the steps `test_fixtures/flat_exposure_search.json`
/// pins for `sequencer/src/flat_wizard/search.rs`, and
/// `test/services/flat_exposure_search_test.dart` holds it to every row.
final class PinnedFlatExposureSteps implements FlatExposureSteps {
  const PinnedFlatExposureSteps();

  @override
  double firstExposure({required double minSecs, required double maxSecs}) =>
      math.sqrt(minSecs * maxSecs).clamp(minSecs, maxSecs);

  @override
  double nextExposure({
    required double currentSecs,
    required double adu,
    required double targetAdu,
    required double minSecs,
    required double maxSecs,
  }) {
    if (adu <= 0) return (minSecs + maxSecs) / 2;
    var ratio = (targetAdu / adu).clamp(0.33, 3.0);
    if (ratio > 2.0 || ratio < 0.5) ratio = 1.0 + (ratio - 1.0) * 0.7;
    return (currentSecs * ratio).clamp(minSecs, maxSecs);
  }

  @override
  bool cannotChange({required double currentSecs, required double nextSecs}) =>
      (nextSecs - currentSecs).abs() <= math.max(1e-9, currentSecs * 1e-6);
}
