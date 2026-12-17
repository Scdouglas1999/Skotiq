import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/services/site_change/new_site.dart';

void main() {
  NewSiteCandidate? ask({
    double promptKm = 5,
    double storedLatitude = 40.0,
    double storedLongitude = -75.0,
    double latitude = 40.0,
    double longitude = -75.0,
    Set<String> asked = const {},
  }) => newSiteCandidate(
    promptKm: promptKm,
    storedLatitude: storedLatitude,
    storedLongitude: storedLongitude,
    latitude: latitude,
    longitude: longitude,
    source: NewSiteSource.mount,
    askedKeys: asked,
  );

  test('one degree of latitude is about 111 km', () {
    expect(siteDistanceKm(40, -75, 41, -75), closeTo(111.2, 0.2));
  });

  test('asks about a place further away than the distance set', () {
    final candidate = ask(latitude: 40.1);
    expect(candidate, isNotNull);
    expect(candidate!.distanceKm, closeTo(11.1, 0.1));
  });

  test('does not ask within the distance, when off, or for an unset site', () {
    expect(ask(latitude: 40.02), isNull);
    expect(ask(latitude: 41, promptKm: 0), isNull);
    expect(ask(storedLatitude: 0, storedLongitude: 0, latitude: 41), isNull);
  });

  test('asks once per place', () {
    final first = ask(latitude: 41)!;
    expect(ask(latitude: 41.001, asked: {first.key}), isNull);
    expect(ask(latitude: 42, asked: {first.key}), isNotNull);
  });
}
