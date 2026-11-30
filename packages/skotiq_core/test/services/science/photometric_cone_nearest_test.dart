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

  group('cone filter', () {
    test('keeps stars within the radius at mid latitude, either side of 0', () {
      expect(
        _coneRas(
          [(0.09, 20.0, 0.5), (359.92, 20.0, 0.5), (0.2, 20.0, 0.5)],
          ra: 0,
          dec: 20,
          radius: 0.1,
        ),
        [0.09, 359.92],
      );
    });

    test('near the pole a star across it is measured on the sphere', () {
      // Both at Dec 89.9 on opposite sides of the pole: 0.2 deg apart.
      expect(_coneRas([(180.0, 89.9, 0.5)], ra: 0, dec: 89.9, radius: 0.25), [
        180.0,
      ]);
    });
  });
}

List<double> _coneRas(
  List<(double, double, double)> stars, {
  required double ra,
  required double dec,
  required double radius,
}) => [
  for (final star in PhotometricCatalogService.filterCone(
    _cone(stars).stars,
    raDegrees: ra,
    decDegrees: dec,
    radiusDegrees: radius,
    maxMagnitude: 16,
  ))
    star.raDegrees,
];
