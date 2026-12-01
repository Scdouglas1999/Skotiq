import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        ApiFloorSample,
        ApiNightScore,
        ApiNightSky,
        ApiNightTarget,
        ApiSchedulerTarget,
        ApiScoringWeights,
        ApiTargetScoreNow;
import 'package:skotiq_core/backend.dart' show TargetScoring;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/database.dart' show DbTarget;
import 'package:skotiq_core/utils.dart';

import '../fakes/fake_target_scoring.dart';

class _MockLogger extends Mock implements LoggingService {}

/// A scorer that is not there: a phone with no native library and no host.
class _NoScorer implements TargetScoring {
  @override
  Future<List<ApiNightScore>> scoreTargetsForNight({
    required ApiNightSky sky,
    required List<ApiNightTarget> targets,
    required ApiScoringWeights weights,
  }) async => throw StateError('no native library');

  @override
  Future<List<ApiTargetScoreNow>> rankSchedulerTargets({
    required double latitudeDeg,
    required double longitudeDeg,
    required int nowUnixMs,
    required List<ApiSchedulerTarget> targets,
    required ApiScoringWeights weights,
    required List<ApiFloorSample> floor,
  }) async => throw StateError('no native library');
}

DbTarget _m31() => DbTarget(
  id: 0,
  name: 'M31',
  catalogId: 'M31',
  objectType: 'Galaxy',
  ra: 0.712,
  dec: 41.2,
  minAltitude: 30,
  priority: 5,
  totalPlannedSubs: 0,
  capturedSubs: 0,
  totalIntegrationSecs: 0,
  goalIntegrationSecs: 0,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
  isFavorite: false,
);

const _floor = AltitudeFloor(horizon: null, minimumDeg: 30);

void main() {
  setUpAll(() => registerFallbackValue(''));

  test(
    'an object the scorer cannot score is still suggested, at score 0',
    () async {
      final logger = _MockLogger();
      final service = TargetSuggestionService(
        loggingService: logger,
        scorer: TargetScorer(_NoScorer()),
      );
      final suggestion = await service.forCatalogObject(
        target: _m31(),
        latitude: 40,
        longitude: -75,
        observationTime: DateTime.utc(2026, 11, 16, 1),
        floor: _floor,
      );
      expect(suggestion, isNotNull);
      expect(suggestion!.totalScore, 0);
      // M31 culminates near the zenith at 40 N on a November night.
      expect(suggestion.visibility.peakAltitude, greaterThan(80));
      // Its time above the floor is still the floor's own answer.
      final night = planningNight(
        now: DateTime.utc(2026, 11, 16, 1),
        latitudeDeg: 40,
        longitudeDeg: -75,
      )!;
      final above = _floor.windowAbove(
        raDeg: 0.712 * 15,
        decDeg: 41.2,
        from: night.start,
        until: night.end,
        latitudeDeg: 40,
        longitudeDeg: -75,
      )!;
      expect(suggestion.visibility.aboveFloorFrom, above.start);
      expect(suggestion.visibility.aboveFloorUntil, above.end);
      expect(
        suggestion.visibility.hoursAboveMinAlt,
        above.end.difference(above.start).inSeconds / 3600,
      );
      expect(suggestion.visibility.hoursAboveMinAlt, greaterThan(4));
      verify(
        () => logger.warning(
          any(that: contains('Could not score M31')),
          source: any(named: 'source'),
        ),
      ).called(1);
    },
  );

  test('under midnight sun there is no suggestion', () async {
    final service = TargetSuggestionService(
      loggingService: _MockLogger(),
      scorer: TargetScorer(FakeTargetScoring()),
    );
    final suggestion = await service.forCatalogObject(
      target: _m31(),
      latitude: 78.2,
      longitude: 15.6,
      observationTime: DateTime.utc(2024, 6, 21, 22),
      floor: _floor,
    );
    expect(suggestion, isNull);
  });
}
