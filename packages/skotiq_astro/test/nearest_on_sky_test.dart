import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:test/test.dart';

typedef _Star = ({String id, double ra, double dec});

({_Star item, double separationDeg})? _nearest(
  List<_Star> stars,
  double ra,
  double dec, {
  double max = double.infinity,
}) => nearestOnSky(
  stars,
  raDeg: ra,
  decDeg: dec,
  raDegOf: (s) => s.ra,
  decDegOf: (s) => s.dec,
  maxSeparationDeg: max,
);

void main() {
  test('picks the closest entry and reports its separation', () {
    final hit = _nearest(
      const [
        (id: 'far', ra: 10.0, dec: 10.0),
        (id: 'near', ra: 10.001, dec: 10.0),
      ],
      10.0009,
      10.0,
    );
    expect(hit!.item.id, 'near');
    expect(hit.separationDeg * 3600, closeTo(0.3545, 1e-3));
  });

  test('measures across RA 0/360', () {
    final hit = _nearest(
      const [
        (id: 'same-side', ra: 0.01, dec: 0.0),
        (id: 'across', ra: 359.9995, dec: 0.0),
      ],
      0.0005,
      0.0,
    );
    expect(hit!.item.id, 'across');
    expect(hit.separationDeg * 3600, closeTo(3.6, 1e-6));
  });

  test('ignores entries past the radius, inclusive at the edge', () {
    const stars = [(id: 'a', ra: 0.0, dec: 1.0)];
    expect(_nearest(stars, 0, 0, max: 0.999), isNull);
    expect(_nearest(stars, 0, 0, max: 1.0)!.item.id, 'a');
  });

  test('the earlier entry wins an exact tie; empty input is null', () {
    final hit = _nearest(
      const [
        (id: 'first', ra: 1.0, dec: 0.0),
        (id: 'second', ra: 359.0, dec: 0.0),
      ],
      0,
      0,
    );
    expect(hit!.item.id, 'first');
    expect(_nearest(const [], 0, 0), isNull);
  });
}
