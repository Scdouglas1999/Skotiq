import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';

PhotometricConeResult _cone(List<(double, double, double)> stars) =>
    PhotometricConeResult(
      source: PhotometricCatalogSource.localHyg,
      stars: [
        for (final (ra, dec, bv) in stars)
          PhotometricCatalogStar(
            raDegrees: ra,
            decDegrees: dec,
            magV: 12,
            colorIndexBv: bv,
          ),
      ],
    );

double? _bvNear(PhotometricConeResult cone, double ra, double dec) => cone
    .nearest(raDegrees: ra, decDegrees: dec, maxSeparationArcsec: 3)
    ?.colorIndexBv;

void main() {
  test('the nearest star within the radius gives the color', () {
    final cone = _cone([(120.0, 30.0, 0.4), (120.0005, 30.0, 0.9)]);
    expect(_bvNear(cone, 120.0004, 30.0), 0.9);
  });

  test('nothing within the radius is null', () {
    final cone = _cone([(120.0, 30.0, 0.4)]);
    expect(_bvNear(cone, 120.0, 30.001), isNull);
  });

  test('a star across RA 0/360 is the same star', () {
    final cone = _cone([(359.9998, 10.0, 0.65)]);
    expect(_bvNear(cone, 0.0002, 10.0), 0.65);
    final back = _cone([(0.0002, -20.0, 1.1)]);
    expect(_bvNear(back, 359.9998, -20.0), 1.1);
  });
}
