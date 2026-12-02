import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/analytics/analytics_screen.dart'
    show dbSessionImagesProvider;
import 'package:skotiq_app/screens/analytics/widgets/science_analytics_tab.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/provider_teardown.dart';

/// The Science tab's dialog confirm and its Retry beside an error keep their
/// button roles.
class _UnreadableSettings extends ScienceSettingsNotifier {
  @override
  Future<ScienceSettings> build() async => throw StateError('settings db');
}

class _SelectionNotifier extends SciencePhotometrySelectionNotifier {
  @override
  Future<SciencePhotometrySelection> build() async =>
      const SciencePhotometrySelection();
}

const _sessionId = 7;

ImagingSession _session() => ImagingSession(
      id: _sessionId,
      name: 'Andromeda night',
      startTime: DateTime(2026, 6, 11, 21),
      totalExposures: 40,
      successfulExposures: 40,
      failedExposures: 0,
      totalIntegrationSecs: 4800,
      autofocusCount: 2,
      status: 'completed',
    );

NarratorEvent _event() => NarratorEvent(
      id: 1,
      sessionId: _sessionId,
      timestamp: DateTime(2026, 6, 11, 22, 15),
      eventType: 'quality.hfr_drift',
      category: NarratorCategory.quality,
      severity: NarratorSeverity.info,
      headline: 'Focus held steady through the meridian flip',
      dedupeKey: 'k1',
    );

List<Override> _overrides(
  SkotiqDatabase database, {
  List<NarratorEvent> narratorEvents = const [],
}) =>
    [
      databaseProvider.overrideWithValue(database),
      allSessionsProvider.overrideWith(
        (ref) => Stream.value(<ImagingSession>[_session()]),
      ),
      sessionPhotometryProvider.overrideWith(
        (ref, id) => Stream.value(const <PhotometryMeasurementRow>[]),
      ),
      sessionTransparencySamplesProvider.overrideWith(
        (ref, id) => Stream.value(const <TransparencySampleRow>[]),
      ),
      sessionFrameCalibrationsProvider.overrideWith(
        (ref, id) => Stream.value(const <FramePhotometricCalibrationRow>[]),
      ),
      sessionPsfTilesProvider.overrideWith(
        (ref, id) => Stream.value(const <PsfFieldTileRow>[]),
      ),
      sessionResidualVectorsProvider.overrideWith(
        (ref, id) => Stream.value(const <AstrometryResidualVectorRow>[]),
      ),
      sessionMovingObjectCandidatesProvider.overrideWith(
        (ref, id) => Stream.value(const <MovingObjectCandidateRow>[]),
      ),
      sessionLineRatioProductsProvider.overrideWith(
        (ref, id) => Stream.value(const <LineRatioProductRow>[]),
      ),
      sessionFrameQualityMetricsProvider.overrideWith(
        (ref, id) => Stream.value(const <ScienceFrameQualityMetricsRow>[]),
      ),
      frameTileMetricsProvider.overrideWith(
        (ref, frame) => Stream.value(const <ScienceTileMetricRow>[]),
      ),
      dbSessionImagesProvider.overrideWith(
        (ref, id) => Stream.value(const <DbCapturedImage>[]),
      ),
      narratorFeedProvider.overrideWith(
        (ref, id) => Stream.value(narratorEvents),
      ),
      sciencePhotometrySelectionProvider.overrideWith(_SelectionNotifier.new),
    ];

Future<void> _pumpTab(WidgetTester tester, List<Override> overrides) async {
  // The test font draws every glyph a full em wide, so the three-column grid
  // needs more room than the app's font does.
  tester.view.physicalSize = const Size(2400, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(body: ScienceAnalyticsTab()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SkotiqDatabase database;
  setUpAll(() => database = SkotiqDatabase.forTesting(NativeDatabase.memory()));
  tearDownAll(() => database.close());

  testWidgets('the AAVSO export confirm is primary and the settings Retry '
      'secondary', (tester) async {
    await _pumpTab(tester, [
      ..._overrides(database),
      sessionLightCurveProvider.overrideWith(
        (ref, key) => [
          LightCurvePoint(
            timestamp: DateTime(2026, 6, 11, 23),
            flux: 1000,
            differentialMagnitude: 0.2,
            snr: 80,
            uncertainty: 0.01,
            filter: 'V',
          ),
        ],
      ),
      scienceSettingsProvider.overrideWith(_UnreadableSettings.new),
    ]);

    ButtonVariant role(String label) => tester
        .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, label).last)
        .variant;
    expect(find.textContaining('Could not load science settings'),
        findsWidgets);
    // Retry beside an error is secondary.
    expect(role('Retry'), ButtonVariant.secondary);

    final export = find.widgetWithText(SkotiqButton, 'Export to AAVSO');
    await tester.ensureVisible(export);
    await tester.pumpAndSettle();
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(find.text('Export to AAVSO'), findsWidgets);
    // The dialog's confirm is primary, its dismissal ghost.
    expect(role('Export'), ButtonVariant.primary);
    expect(role('Cancel'), ButtonVariant.ghost);
    await tester.tap(find.widgetWithText(SkotiqButton, 'Cancel').last);
    await tester.pumpAndSettle();

    await settleProviderTeardown(tester);
  });
}
