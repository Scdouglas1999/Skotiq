import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/utils/plan_tonight_sequencer_helper.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show WarningType;
import 'package:skotiq_core/database.dart' as ndb;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart';

import '../../../skotiq_core/test/fakes/fake_target_scoring.dart';
import '../harness/mock_database.dart' show inMemoryDatabaseOverride;

class _SiteSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(latitude: 40, longitude: -75);
}

class _MockLogger extends Mock implements LoggingService {}

class _FakeGoalService extends Mock implements IntegrationGoalService {}

const _profile = EquipmentProfileModel(
  id: 1,
  name: 'OSC, no filter wheel',
  focalLength: 250,
  aperture: 51,
  cameraName: 'ZWO ASI2600MC Pro',
);

const _exposureContext = SmartNightExposureContext(
  camera: CameraExposureSpec(readNoiseE: 1.5, fullWellE: 51000, qePeak: 0.91),
  bortleClass: 5,
  focalLengthMm: 250,
  apertureMm: 51,
  pixelSizeMicrons: 3.76,
  userCapSeconds: 300,
  floorSeconds: 10,
);

/// 20:00 at the site on a November evening.
final _evening = DateTime.utc(2026, 11, 16, 1);

class _StoppedClock implements Clock {
  const _StoppedClock(this.at);
  final DateTime at;

  @override
  DateTime now() => at.toLocal();
  @override
  DateTime nowUtc() => at.toUtc();
  @override
  Duration get utcOffset => at.toLocal().timeZoneOffset;
  @override
  DateTime fromUtc(DateTime utc) => utc.toLocal();
}

ndb.DbTarget _row({
  required int id,
  required String name,
  required double ra,
  required double dec,
}) =>
    ndb.DbTarget(
      id: id,
      name: name,
      catalogId: name,
      objectType: 'Galaxy',
      ra: ra,
      dec: dec,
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

class _Library implements TargetLibraryService {
  _Library({this.existing});

  final ndb.DbTarget? existing;
  final ensured = <String>[];

  @override
  Future<ndb.DbTarget> ensureCatalogTarget({
    required String targetName,
    required double raHours,
    required double decDegrees,
    String? catalogId,
    String? objectType,
    String? constellation,
    double? magnitude,
    double? sizeArcmin,
  }) async {
    ensured.add(targetName);
    return _row(id: 77, name: targetName, ra: raHours, dec: decDegrees);
  }

  @override
  Future<ndb.DbTarget?> findCatalogTarget({
    required String targetName,
    required double raHours,
    required double decDegrees,
    String? catalogId,
  }) async =>
      existing;

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError(
      'Unexpected TargetLibraryService call: ${invocation.memberName}');
}

const _floor = AltitudeFloor(horizon: null, minimumDeg: 30);

Future<T> _withRef<T>(
  WidgetTester tester,
  List<Override> overrides,
  Future<T> Function(WidgetRef ref) body,
) async {
  late WidgetRef captured;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            captured = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  await tester.pump();
  return tester.runAsync(() => body(captured)).then((value) => value as T);
}

void main() {
  late TargetSuggestionService service;
  late _Library library;

  setUp(() {
    service = TargetSuggestionService(
      loggingService: _MockLogger(),
      scorer: TargetScorer(FakeTargetScoring()),
    );
    library = _Library();
  });

  List<Override> overrides() => [
        inMemoryDatabaseOverride(),
        clockProvider.overrideWithValue(_StoppedClock(_evening)),
        appSettingsProvider.overrideWith(_SiteSettings.new),
        altitudeFloorProvider.overrideWithValue(_floor),
        targetLibraryServiceProvider.overrideWithValue(library),
        targetSuggestionServiceProvider.overrideWithValue(service),
      ];

  testWidgets('a target sent from the sky chart has the Planner\'s figures',
      (tester) async {
    final fromChart = await _withRef(
      tester,
      overrides(),
      (ref) => catalogTargetSuggestion(
        ref: ref,
        targetName: 'M31',
        raHours: 0.712,
        decDegrees: 41.2,
        catalogId: 'M31',
        objectType: 'Galaxy',
      ),
    );
    final fromPlanner = (await tester.runAsync(
      () => service.getSuggestionsForTonight(
        config: const TargetSuggestionConfig(minScore: 0),
        latitude: 40,
        longitude: -75,
        targets: [_row(id: 77, name: 'M31', ra: 0.712, dec: 41.2)],
        sessions: const [],
        observationTime: _evening,
        floor: _floor,
      ),
    ))!
        .single;

    expect(fromChart.totalScore, fromPlanner.totalScore);
    expect(fromChart.totalScore, isNot(70));
    expect(fromChart.visibility.aboveFloorFrom, isNotNull);
    expect(
      fromChart.visibility.aboveFloorFrom,
      fromPlanner.visibility.aboveFloorFrom,
    );
    expect(
      fromChart.visibility.aboveFloorUntil,
      fromPlanner.visibility.aboveFloorUntil,
    );
    expect(
      fromChart.visibility.hoursAboveMinAlt,
      fromPlanner.visibility.hoursAboveMinAlt,
    );
    expect(
        fromChart.visibility.peakAltitude, fromPlanner.visibility.peakAltitude);
  });

  testWidgets('a target that never clears the floor tonight scores 0',
      (tester) async {
    final suggestion = await _withRef(
      tester,
      overrides(),
      (ref) => catalogTargetSuggestion(
        ref: ref,
        targetName: 'Small Magellanic Cloud',
        raHours: 0.88,
        decDegrees: -72.8,
        objectType: 'Galaxy',
      ),
    );
    expect(suggestion.totalScore, 0);
    expect(suggestion.visibility.hoursAboveMinAlt, 0);
    expect(suggestion.visibility.peakAltitude, lessThan(0));
    expect(
      suggestion.warnings.map((w) => w.type),
      contains(WarningType.belowHorizon),
    );
  });

  testWidgets('making a suggestion writes no library row', (tester) async {
    final suggestion = await _withRef(
      tester,
      overrides(),
      (ref) => catalogTargetSuggestion(
        ref: ref,
        targetName: 'M31',
        raHours: 0.712,
        decDegrees: 41.2,
        objectType: 'Galaxy',
      ),
    );
    expect(library.ensured, isEmpty);
    expect(suggestion.targetId, 0);
  });

  testWidgets('an object already in the library keeps its row', (tester) async {
    library = _Library(
      existing: _row(id: 12, name: 'M31', ra: 0.712, dec: 41.2),
    );
    final suggestion = await _withRef(
      tester,
      overrides(),
      (ref) => catalogTargetSuggestion(
        ref: ref,
        targetName: 'Andromeda Galaxy',
        raHours: 0.712,
        decDegrees: 41.2,
        objectType: 'Galaxy',
      ),
    );
    expect(library.ensured, isEmpty);
    expect(suggestion.targetId, 12);
    expect(suggestion.targetName, 'Andromeda Galaxy');
  });

  testWidgets('adding the object to a sequence puts it in the library',
      (tester) async {
    late WidgetRef ref;
    late BuildContext context;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(),
          activeEquipmentProfileProvider.overrideWithValue(null),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (c, r, _) {
                ref = r;
                context = c;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    final suggestion = (await tester.runAsync(
      () => catalogTargetSuggestion(
        ref: ref,
        targetName: 'M31',
        raHours: 0.712,
        decDegrees: 41.2,
        objectType: 'Galaxy',
      ),
    ))!;
    expect(library.ensured, isEmpty);
    // With no equipment profile the options dialog refuses after the target
    // is in the library.
    await tester.runAsync(
      () => addPlanTonightTargetToSequencer(
        context: context,
        ref: ref,
        target: suggestion,
      ),
    );
    expect(library.ensured, ['M31']);
    await tester.pump();
  });

  testWidgets('a plan built from the sky chart gets the Planner\'s window',
      (tester) async {
    final goals = _FakeGoalService();
    when(() => goals.progressForTarget(any()))
        .thenAnswer((_) async => const []);
    final planner = (await tester.runAsync(
      () => service.getSuggestionsForTonight(
        config: const TargetSuggestionConfig(minScore: 0),
        latitude: 40,
        longitude: -75,
        targets: [_row(id: 77, name: 'M31', ra: 0.712, dec: 41.2)],
        sessions: const [],
        observationTime: _evening,
        floor: _floor,
      ),
    ))!
        .single;
    final (fromChart, fromPlanner) = await _withRef(
      tester,
      [
        ...overrides(),
        activeEquipmentProfileProvider.overrideWithValue(_profile),
        effectiveFiltersProvider.overrideWithValue(const []),
        smartNightExposureContextProvider.overrideWith(
          (ref) async => _exposureContext,
        ),
        integrationGoalServiceProvider.overrideWithValue(goals),
      ],
      (ref) async {
        final chart = await catalogTargetSuggestion(
          ref: ref,
          targetName: 'M31',
          raHours: 0.712,
          decDegrees: 41.2,
          catalogId: 'M31',
          objectType: 'Galaxy',
        );
        return (
          await buildPlanTonightTargetSequenceFromSuggestion(
            ref: ref,
            target: chart,
          ),
          await buildPlanTonightTargetSequenceFromSuggestion(
            ref: ref,
            target: planner,
          ),
        );
      },
    );
    expect(
      fromChart.plannedTarget.windowStart,
      fromPlanner.plannedTarget.windowStart,
    );
    expect(
      fromChart.plannedTarget.windowEnd,
      fromPlanner.plannedTarget.windowEnd,
    );
    expect(
      fromChart.plannedTarget.integrationSecs,
      fromPlanner.plannedTarget.integrationSecs,
    );
  });
}
