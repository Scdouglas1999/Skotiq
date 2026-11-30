/// Order statistics over samples of doubles.
///
/// Every function answers null for no samples; callers choose what an empty
/// sample means for them. Inputs are never modified.
abstract final class SampleStats {
  /// The middle value of [values], or the mean of the two middle values
  /// for an even count.
  static double? median(Iterable<double> values) =>
      medianOfSorted(values.toList()..sort());

  /// [median] of [values], or [ifEmpty] when there are none.
  static double medianOr(Iterable<double> values, {required double ifEmpty}) {
    final sorted = values.toList()..sort();
    return sorted.isEmpty ? ifEmpty : medianOfSorted(sorted)!;
  }

  /// [median] of [sorted], which is already in ascending order.
  static double? medianOfSorted(List<double> sorted) {
    final n = sorted.length;
    if (n == 0) return null;
    final mid = n ~/ 2;
    return n.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2.0;
  }

  /// The [fraction] quantile (clamped to 0..1) of [sorted], already in
  /// ascending order, interpolated linearly between neighboring samples.
  static double? percentileOfSorted(List<double> sorted, double fraction) {
    if (sorted.isEmpty) return null;
    final position = (sorted.length - 1) * fraction.clamp(0.0, 1.0);
    final lo = position.floor();
    final hi = position.ceil();
    if (lo == hi) return sorted[lo];
    final t = position - lo;
    return sorted[lo] * (1.0 - t) + sorted[hi] * t;
  }

  /// [percentileOfSorted], or [ifEmpty] when [sorted] is empty.
  static double percentileOfSortedOr(
    List<double> sorted,
    double fraction, {
    required double ifEmpty,
  }) => sorted.isEmpty ? ifEmpty : percentileOfSorted(sorted, fraction)!;
}
