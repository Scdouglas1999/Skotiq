// The planner's sidereal time, Sun, Moon and twilight answer the shared
// cases in test_fixtures/ephemeris/cases.json, which the run's sequencer
// answers too (solar.rs and scheduling/ephemeris.rs) within the fixture's
// tolerances.

import 'dart:convert';
import 'dart:io';

import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:test/test.dart';

import '../../skotiq_core/test/harness/fixture.dart';

const _fixturePath = 'ephemeris/cases.json';

typedef _Site = ({double latitude, double longitude});

String? _iso(DateTime? t) => t?.toUtc().toIso8601String();

Map<String, Object?> _instantAnswers(DateTime at, _Site site) {
  final (sunRa, sunDec) = AstronomyCalculations.sunPosition(at);
  final (sunAlt, sunAz) = AstronomyCalculations.sunAltAz(
    dt: at,
    latitudeDeg: site.latitude,
    longitudeDeg: site.longitude,
  );
  final (moonRa, moonDec, _) = AstronomyCalculations.moonPosition(at);
  return {
    'julian_date': AstronomyCalculations.julianDate(at),
    'lst_hours': AstronomyCalculations.localSiderealTime(at, site.longitude),
    'sun_ra_hours': sunRa / 15.0,
    'sun_dec_degrees': sunDec,
    'sun_altitude_degrees': sunAlt,
    'sun_azimuth_degrees': sunAz,
    'moon_ra_degrees': moonRa,
    'moon_dec_degrees': moonDec,
    'moon_illumination_percent': AstronomyCalculations.moonIllumination(at),
  };
}

Map<String, Object?> _twilightAnswers(DateTime noon, _Site site) {
  final night = AstronomyCalculations.twilightTimesNear(
    instant: noon,
    latitudeDeg: site.latitude,
    longitudeDeg: site.longitude,
  );
  return {
    'civil_dusk': _iso(night.civilDusk),
    'nautical_dusk': _iso(night.nauticalDusk),
    'astronomical_dusk': _iso(night.astronomicalDusk),
    'astronomical_dawn': _iso(night.astronomicalDawn),
    'nautical_dawn': _iso(night.nauticalDawn),
    'civil_dawn': _iso(night.civilDawn),
  };
}

void main() {
  final file = fixtureFile(_fixturePath);
  final fixture = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final sites = {
    for (final entry in (fixture['sites'] as Map<String, dynamic>).entries)
      entry.key: (
        latitude: ((entry.value as Map)['latitude'] as num).toDouble(),
        longitude: ((entry.value as Map)['longitude'] as num).toDouble(),
      ),
  };
  final instants = (fixture['instants'] as List).cast<Map<String, dynamic>>();
  final twilight = (fixture['twilight'] as List).cast<Map<String, dynamic>>();

  // Maintenance: write this side's answers into the fixture.
  if (Platform.environment['EPHEMERIS_FIXTURE_WRITE'] == '1') {
    test('writes the fixture', () {
      for (final c in instants) {
        c.addAll(
          _instantAnswers(DateTime.parse(c['at'] as String), sites[c['site']]!),
        );
      }
      for (final c in twilight) {
        c.addAll(
          _twilightAnswers(
            DateTime.parse(c['noon'] as String),
            sites[c['site']]!,
          ),
        );
      }
      file.writeAsStringSync(
        '${const JsonEncoder.withIndent(' ').convert(fixture)}\n',
      );
    });
    return;
  }

  test('sidereal time, the Sun and the Moon at each instant', () {
    for (final c in instants) {
      final got = _instantAnswers(
        DateTime.parse(c['at'] as String),
        sites[c['site']]!,
      );
      for (final entry in got.entries) {
        expect(
          entry.value,
          closeTo((c[entry.key] as num).toDouble(), 1e-9),
          reason: '${entry.key} at ${c['at']}',
        );
      }
    }
  });

  test('each night\'s dusks and dawns', () {
    for (final c in twilight) {
      final got = _twilightAnswers(
        DateTime.parse(c['noon'] as String),
        sites[c['site']]!,
      );
      for (final entry in got.entries) {
        expect(
          entry.value,
          c[entry.key],
          reason: '${entry.key} of ${c['site']} after ${c['noon']}',
        );
      }
    }
  });

  test('the fixture holds both a full night and a night with no dark', () {
    expect(twilight.where((c) => c['astronomical_dawn'] != null), isNotEmpty);
    expect(twilight.where((c) => c['civil_dusk'] == null), isNotEmpty);
  });
}
