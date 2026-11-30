// A linked client's ranking request and the host's scores cross the network
// field for field, so the client's autopilot reads what the host's scorer
// said.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiFloorSample,
        ApiSchedulerTarget,
        ApiScoreSkip,
        ApiScoringWeights,
        ApiTargetScoreNow;
import 'package:skotiq_core/backend.dart' show TargetScoringWire;

Map<String, dynamic> _overTheWire(Object json) =>
    jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

void main() {
  test('a ranking request keeps each target\'s floor and moon gate', () {
    const weights = ApiScoringWeights(
      altitude: 1,
      moonDistance: 1,
      transitProximity: 1,
      darkness: 0,
      airmass: 0,
    );
    final read = TargetScoringWire.readRankRequest(
      _overTheWire(
        TargetScoringWire.rankRequest(
          latitudeDeg: 45,
          longitudeDeg: -93,
          nowUnixMs: 1768456800000,
          targets: const [
            ApiSchedulerTarget(
              id: '0',
              name: 'M81',
              raHours: 9.93,
              decDegrees: 69.07,
              priority: 3,
              floor: [
                ApiFloorSample(azimuthDeg: 0, altitudeDeg: 20),
                ApiFloorSample(azimuthDeg: 180, altitudeDeg: 45),
              ],
              minMoonSeparationDeg: 40,
            ),
            ApiSchedulerTarget(
              id: '1',
              name: 'M42',
              raHours: 5.59,
              decDegrees: -5.39,
              priority: 0,
              floor: [],
            ),
          ],
          weights: weights,
          floor: const [ApiFloorSample(azimuthDeg: 0, altitudeDeg: 30)],
        ),
      ),
    );
    expect(read.targets[0].floor, const [
      ApiFloorSample(azimuthDeg: 0, altitudeDeg: 20),
      ApiFloorSample(azimuthDeg: 180, altitudeDeg: 45),
    ]);
    expect(read.targets[0].minMoonSeparationDeg, 40);
    expect(read.targets[1].floor, isEmpty);
    expect(read.targets[1].minMoonSeparationDeg, isNull);
  });

  test('a score keeps its gate, time left and the Moon\'s light', () {
    const sent = [
      ApiTargetScoreNow(
        targetId: '0',
        totalScore: 61.5,
        altitudeScore: 80,
        moonDistanceScore: 40,
        transitProximityScore: 90,
        darknessScore: 100,
        airmassScore: 90,
        altitudeDeg: 52,
        azimuthDeg: 30,
        airmass: 1.27,
        moonDistanceDeg: 25,
        runnable: false,
        skipReason: 'within 25° of the moon',
        skip: ApiScoreSkip.nearMoon,
        hoursUntilBelowFloor: 4.5,
        moonIlluminationPercent: 72,
      ),
      ApiTargetScoreNow(
        targetId: '1',
        totalScore: 70,
        altitudeScore: 80,
        moonDistanceScore: 60,
        transitProximityScore: 90,
        darknessScore: 100,
        airmassScore: 90,
        altitudeDeg: 60,
        azimuthDeg: 0,
        airmass: 1.15,
        moonDistanceDeg: 90,
        runnable: true,
        skipReason: null,
        skip: null,
        hoursUntilBelowFloor: null,
        moonIlluminationPercent: 72,
      ),
    ];
    final read = TargetScoringWire.readRankResponse(
      jsonDecode(jsonEncode(TargetScoringWire.rankResponse(sent)))
          as List<dynamic>,
    );
    expect(read, sent);
  });
}
