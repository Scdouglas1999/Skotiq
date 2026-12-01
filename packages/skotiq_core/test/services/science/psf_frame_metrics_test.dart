import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/services/science/psf_frame_metrics.dart';

PsfFieldTileRow _tile(
  int? frame, {
  required double fwhm,
  double eccentricity = 0.3,
  int stars = 5,
}) => PsfFieldTileRow(
  id: 0,
  capturedImageId: frame,
  tileRow: 0,
  tileCol: 0,
  starCount: stars,
  medianFwhm: fwhm,
  medianHfr: fwhm / 2,
  medianEccentricity: eccentricity,
  roundness: 1,
  timestamp: DateTime.utc(2026, 11, 30),
);

void main() {
  test('a frame reads the median of its tiles that found stars', () {
    final metrics = psfMetricsByFrame([
      _tile(1, fwhm: 2.0),
      _tile(1, fwhm: 2.2),
      _tile(1, fwhm: 9.0),
      _tile(1, fwhm: 50.0, stars: 0),
      _tile(1, fwhm: double.nan),
      _tile(1, fwhm: 0),
    ]);
    expect(metrics[1]!.fwhm, 2.2);
    expect(metrics[1]!.eccentricity, 0.3);
  });

  test('tiles without a frame, other frames and empty frames are left out', () {
    final metrics = psfMetricsByFrame(
      [
        _tile(null, fwhm: 2.0),
        _tile(1, fwhm: 2.0),
        _tile(2, fwhm: 3.0),
        _tile(3, fwhm: 0, eccentricity: 0, stars: 4),
      ],
      frameIds: {1, 3},
    );
    expect(metrics.keys, [1]);
  });
}
