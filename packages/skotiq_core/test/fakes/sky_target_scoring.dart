import 'dart:math' as math;

import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiFloorSample,
        ApiNightScore,
        ApiNightSky,
        ApiNightTarget,
        ApiSchedulerTarget,
        ApiScoreSkip,
        ApiScoringWeights,
        ApiTargetScoreNow;
import 'package:skotiq_core/backend.dart' show TargetScoring;
import 'package:skotiq_core/services.dart' show TargetScorer;

/// A [TargetScorer] whose sky is the app's own ([AstronomyCalculations]),
/// for tests of the autopilot and other callers of the step's ranking.
final TargetScorer skyScorer = TargetScorer(SkyTargetScoring());

/// A [TargetScoring] for tests of the scorer's callers. Where a target
/// stands, its Moon separation, the Moon's light and the time left above its
/// floor come from the app's own sky, so a test can place targets by real
/// geometry; the gates are the scorer's (floor toward the target's azimuth,
/// then a Moon that is up, at least 10 % lit and nearer than the gate). The
/// altitude axis is the scorer's curve, measured from the true horizon; the
/// other axes are a plain stand-in, since the scorer's own are tested in the
/// native sequencer: closeness to the meridian over 12 h, and Moon
/// separation over 180.
class SkyTargetScoring implements TargetScoring {
  final rankRequests = <List<ApiSchedulerTarget>>[];

  @override
  Future<List<ApiTargetScoreNow>> rankSchedulerTargets({
    required double latitudeDeg,
    required double longitudeDeg,
    required int nowUnixMs,
    required List<ApiSchedulerTarget> targets,
    required ApiScoringWeights weights,
    required List<ApiFloorSample> floor,
  }) async {
    rankRequests.add(targets);
    final now = DateTime.fromMillisecondsSinceEpoch(nowUnixMs, isUtc: true);
    final (moonRa, moonDec, _) = AstronomyCalculations.moonPosition(now);
    final illumination = AstronomyCalculations.moonIllumination(now);
    final (moonAlt, _) = AstronomyCalculations.objectAltAz(
      raDeg: moonRa,
      decDeg: moonDec,
      dt: now,
      latitudeDeg: latitudeDeg,
      longitudeDeg: longitudeDeg,
    );
    final lst = AstronomyCalculations.localSiderealTime(now, longitudeDeg);
    final scores = <ApiTargetScoreNow>[];
    for (final t in targets) {
      final raDeg = t.raHours * 15;
      final samples = _samples(t.floor.isEmpty ? floor : t.floor);
      final (alt, az) = AstronomyCalculations.objectAltAz(
        raDeg: raDeg,
        decDeg: t.decDegrees,
        dt: now,
        latitudeDeg: latitudeDeg,
        longitudeDeg: longitudeDeg,
      );
      final (ra, dec) = AstronomyCalculations.precessFromJ2000ToDate(
        raDeg: raDeg,
        decDeg: t.decDegrees,
        dt: now,
      );
      final separation = AstronomyCalculations.angularSeparation(
        ra1Deg: ra,
        dec1Deg: dec,
        ra2Deg: moonRa,
        dec2Deg: moonDec,
      );
      final gate = t.minMoonSeparationDeg ?? weights.minMoonSeparationDeg;
      final ApiScoreSkip? skip;
      if (samples != null && alt < samples.at(az)) {
        skip = ApiScoreSkip.belowFloor;
      } else if (gate != null &&
          moonAlt > 0 &&
          illumination >= 10 &&
          separation < gate) {
        skip = ApiScoreSkip.nearMoon;
      } else {
        skip = null;
      }
      final sets = firstTimeAgainstFloor(
        (samples ?? AltitudeFloorSamples.flat(0)).at,
        raDeg: raDeg,
        decDeg: t.decDegrees,
        from: now,
        until: now.add(const Duration(days: 1)),
        latitudeDeg: latitudeDeg,
        longitudeDeg: longitudeDeg,
        above: false,
      );
      final hourAngle = AstronomyCalculations.hourAngleHours(ra / 15, lst);
      final altitudeScore = _altitudeScore(alt);
      final transitScore = 100 * (1 - hourAngle.abs() / 12);
      final moonScore = separation / 180 * 100;
      scores.add(
        ApiTargetScoreNow(
          targetId: t.id,
          totalScore: (altitudeScore + transitScore + moonScore) / 3,
          altitudeScore: altitudeScore,
          moonDistanceScore: moonScore,
          transitProximityScore: transitScore,
          darknessScore: 100,
          airmassScore: 100,
          altitudeDeg: alt,
          azimuthDeg: az,
          airmass: alt > 0
              ? 1 / math.sin(alt * math.pi / 180)
              : double.infinity,
          moonDistanceDeg: separation,
          runnable: skip == null,
          skipReason: skip?.name,
          skip: skip,
          hoursUntilBelowFloor: sets == null
              ? null
              : sets.difference(now).inSeconds / 3600,
          moonIlluminationPercent: illumination,
        ),
      );
    }
    return scores;
  }

  @override
  Future<List<ApiNightScore>> scoreTargetsForNight({
    required ApiNightSky sky,
    required List<ApiNightTarget> targets,
    required ApiScoringWeights weights,
  }) => throw UnimplementedError('SkyTargetScoring ranks steps only');

  static double _altitudeScore(double alt) => alt < 0
      ? 0
      : alt < 15
      ? alt * 2
      : alt < 30
      ? 30 + (alt - 15) * 2
      : alt < 60
      ? 60 + (alt - 30) * 1.33
      : 100;

  static AltitudeFloorSamples? _samples(List<ApiFloorSample> floor) =>
      floor.isEmpty
      ? null
      : AltitudeFloorSamples(
          [for (final s in floor) s.azimuthDeg],
          [for (final s in floor) s.altitudeDeg],
        );
}
