import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/weather/radar_provider.dart';

void main() {
  group('GeoBounds.aroundSite', () {
    test('encloses the radius circle plus padding at mid latitude', () {
      final box = GeoBounds.aroundSite(
        latitude: 45,
        longitude: -75,
        radiusKm: 100,
        paddingDeg: 0.25,
      );
      // 100 km is 0.8993 deg of latitude; at 45 deg one degree of longitude
      // is cos(45) as long, so the span widens to 1.2718 deg.
      expect(box.north, closeTo(46.1493, 1e-4));
      expect(box.south, closeTo(43.8507, 1e-4));
      expect(box.east, closeTo(-73.4782, 1e-4));
      expect(box.west, closeTo(-76.5218, 1e-4));
    });

    test('clamps to the valid ranges near the date line and a pole', () {
      final box = GeoBounds.aroundSite(
        latitude: 89.5,
        longitude: 179.9,
        radiusKm: 200,
        paddingDeg: 0.25,
      );
      expect(box.north, 90.0);
      expect(box.east, 180.0);
      expect(box.west, greaterThanOrEqualTo(-180.0));
    });

    test('spans every longitude at the pole itself', () {
      final box = GeoBounds.aroundSite(
        latitude: 90,
        longitude: 10,
        radiusKm: 50,
        paddingDeg: 0,
      );
      expect(box.east, 180.0);
      expect(box.west, -170.0);
    });
  });
}
