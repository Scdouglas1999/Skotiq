import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/utils/sample_stats.dart';

void main() {
  group('median', () {
    test('odd, even and empty samples', () {
      expect(SampleStats.median([3.0, 1.0, 2.0]), 2.0);
      expect(SampleStats.median([4.0, 1.0, 3.0, 2.0]), 2.5);
      expect(SampleStats.median([7.0]), 7.0);
      expect(SampleStats.median(const []), isNull);
    });

    test('leaves the input unsorted', () {
      final values = [3.0, 1.0, 2.0];
      SampleStats.median(values);
      expect(values, [3.0, 1.0, 2.0]);
    });

    test('of an already sorted list', () {
      expect(SampleStats.medianOfSorted([1.0, 2.0, 10.0, 11.0]), 6.0);
      expect(SampleStats.medianOfSorted(const []), isNull);
    });
  });

  group('percentileOfSorted', () {
    const sorted = [10.0, 20.0, 30.0, 40.0, 50.0];

    test('interpolates between neighbors', () {
      expect(SampleStats.percentileOfSorted(sorted, 0.5), 30.0);
      expect(SampleStats.percentileOfSorted(sorted, 0.1), closeTo(14.0, 1e-9));
      expect(SampleStats.percentileOfSorted(sorted, 0.95), closeTo(48.0, 1e-9));
    });

    test('clamps the fraction and handles one and no samples', () {
      expect(SampleStats.percentileOfSorted(sorted, -1), 10.0);
      expect(SampleStats.percentileOfSorted(sorted, 2), 50.0);
      expect(SampleStats.percentileOfSorted(const [5.0], 0.3), 5.0);
      expect(SampleStats.percentileOfSorted(const [], 0.5), isNull);
    });
  });

  test('the Or forms answer the given value for no samples', () {
    expect(SampleStats.medianOr(const [], ifEmpty: 0), 0);
    expect(SampleStats.medianOr(const [], ifEmpty: double.nan), isNaN);
    expect(SampleStats.medianOr([2.0, 1.0], ifEmpty: 0), 1.5);
    expect(SampleStats.percentileOfSortedOr(const [], 0.5, ifEmpty: 0), 0);
    expect(SampleStats.percentileOfSortedOr([1.0, 3.0], 0.5, ifEmpty: 0), 2.0);
  });
}
