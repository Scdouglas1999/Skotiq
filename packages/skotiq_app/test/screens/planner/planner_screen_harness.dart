// PlannerScreen on its own, for tests that drive the filter chips and their
// sheets: no database rows, no scheduler, no network.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/router/app_router.dart' show planTabViews;
import 'package:skotiq_app/screens/planner/planner_screen.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show TargetVisibilityInfo;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

export '../../harness/provider_teardown.dart' show settleProviderTeardown;
import 'scheduler_test_doubles.dart';

class _MockSettingsDao extends Mock implements SettingsDao {}

class _MockLogger extends Mock implements LoggingService {}

class _SiteSettings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async =>
      const AppSettingsState(latitude: 40.0, longitude: -75.0);
}

/// One scored candidate, so Best tonight shows its controls bar rather than
/// the empty state.
const _candidate = TargetSuggestion(
  targetId: 31,
  targetName: 'M31',
  raHours: 0.71,
  decDegrees: 41.27,
  totalScore: 90,
  visibility: TargetVisibilityInfo(
    currentAltitude: 50,
    currentAzimuth: 60,
    airmass: 1.3,
    moonDistance: 90,
    peakAltitude: 80,
    hoursAboveMinAlt: 8,
  ),
);

/// Pumps [PlannerScreen] in a 1280 x 800 window and lets it settle.
///
/// [constellations] are the ones the candidate list offers to the
/// constellation filter.
Future<ProviderContainer> pumpPlannerScreen(
  WidgetTester tester, {
  List<String> constellations = const <String>[],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 800);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  registerFallbackValue('');
  final settingsDao = _MockSettingsDao();
  when(settingsDao.getAllSettings).thenAnswer((_) async => <String, String>{});
  when(() => settingsDao.getSetting(any())).thenAnswer((_) async => null);
  when(() => settingsDao.setSetting(any(), any())).thenAnswer((_) async {});

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inMemoryDatabaseOverride(),
        tonightSuggestionsProvider
            .overrideWith((ref) async => const [_candidate]),
        availableConstellationsProvider.overrideWith((ref) => constellations),
        smartNightExposureContextProvider.overrideWith((ref) async => null),
        appSettingsProvider.overrideWith(() => _SiteSettings()),
        settingsDaoProvider.overrideWithValue(settingsDao),
        loggingServiceProvider.overrideWithValue(_MockLogger()),
        activeTransientAlertsProvider.overrideWith(
          (ref) => Stream.value(const <TransientAlert>[]),
        ),
        schedulerEngineProvider.overrideWithValue(buildTestSchedulerEngine()),
        schedulerStatusProvider.overrideWith(
          (ref) => FakeSchedulerStatusNotifier(
            const SchedulerStatus(state: SchedulerState.idle),
          ),
        ),
        currentSchedulerDecisionProvider.overrideWith(
          (ref) => FakeCurrentSchedulerDecisionNotifier(null),
        ),
        allIntegrationGoalsProvider
            .overrideWith((ref) async => <IntegrationGoal>[]),
        integrationGoalProgressProvider
            .overrideWith((ref, _) async => <IntegrationGoalProgress>[]),
        projectListProvider
            .overrideWith((ref) => Stream.value(const <Project>[])),
        weekForecastProvider.overrideWith(
          (ref) async =>
              const WeekForecast.unavailable('No forecast in tests.'),
        ),
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const PlannerScreen(tabViews: planTabViews),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(PlannerScreen)));
}
