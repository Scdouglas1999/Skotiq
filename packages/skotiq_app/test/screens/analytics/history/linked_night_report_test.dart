// A linked phone shows the night report the imaging host builds for a
// session's Report tab; the Workbench stays on the host.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/analytics/history/night_views/review_view.dart';
import 'package:skotiq_app/screens/analytics/session_review/session_review_controller.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:skotiq_app/screens/analytics/session_review/widgets/growth_curve_panel.dart';
import 'package:skotiq_app/screens/analytics/session_review/widgets/improvement_curve_panel.dart';
import 'package:skotiq_app/widgets/saved_frame/saved_frame_viewer.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/services.dart' show imagingRecordsProvider;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _HostStore extends Mock implements HostRigSettings {
  _HostStore({required this.adminAccess});

  final bool adminAccess;

  @override
  Future<HostSettingsRows> getSettingsStore() async =>
      HostSettingsRows(const {}, adminAccess: adminAccess);
}

/// The host's night-report route.
class _HostReports extends Mock implements HostPostSession {
  final asked = <({int sessionId, bool recompute})>[];
  final previews = <int>[];

  /// A recompute that finds the night as it was.
  bool sameAgain = false;

  /// While set, a recompute waits for it.
  Completer<void>? recomputing;

  @override
  Future<HostNightReview> getNightReview(int sessionId) async =>
      HostNightReview(
        masterId: 9,
        hasPreview: true,
        curve: IntegrationCurve(
          points: const [
            IntegrationCurvePoint(
              n: 12,
              snr: 20,
              fwhm: 2,
              cumulativeIntegrationS: 1440,
            ),
          ],
          recommendation: IntegrationCurve.empty.recommendation,
        ),
        growth: [
          IntegrationGrowthPoint(
            date: DateTime(2026, 6, 7),
            cumulativeIntegrationSeconds: 1440,
            framesToDate: 12,
          ),
        ],
      );

  @override
  Future<Uint8List> getMasterPreview(int masterId) async {
    previews.add(masterId);
    return _png;
  }

  @override
  Future<NightReport> getNightReport(
    int sessionId, {
    bool recompute = false,
  }) async {
    asked.add((sessionId: sessionId, recompute: recompute));
    if (recompute) await recomputing?.future;
    return NightReport(
      sessionId: sessionId,
      score: 41,
      headline: recompute && !sameAgain
          ? 'Analyzed again: dew took the second half'
          : 'Rough night: the optics dewed over',
      findings: const [
        NightFinding(
          id: 'dew_hfr_collapse',
          severity: NightFindingSeverity.critical,
          title: 'Optics likely dewed over',
          explanation: 'HFR jumped and never recovered.',
          evidenceSubIds: [7, 8],
          advice: 'Fit a dew heater.',
        ),
      ],
      createdAt: DateTime.utc(2026, 6, 8, 6),
    );
  }
}

/// The host's frames of the session.
class _HostFrames extends Mock implements ImagingRecords {
  @override
  Future<List<DbCapturedImage>> getImagesForSession(int sessionId) async => [
        for (final id in [7, 8, 9]) _frame(id),
      ];
}

DbCapturedImage _frame(int id) => DbCapturedImage(
      id: id,
      filePath: '/lights/sub_$id.fits',
      fileName: 'sub_$id.fits',
      fileFormat: 'fits',
      sessionId: 42,
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      capturedAt: DateTime.utc(2026, 6, 7, 22, id),
      createdAt: DateTime.utc(2026, 6, 7, 22, id),
      isAccepted: true,
      isPlateSolved: false,
    );

final _png = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_HostReports> pumpLinked(
    WidgetTester tester, {
    required bool adminAccess,
    bool workbench = false,
    ValueNotifier<int>? night,
  }) async {
    final sessionId = night ?? ValueNotifier(42);
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final remote = _MockNetworkBackend();
    when(() => remote.eventStream).thenAnswer((_) => const Stream.empty());
    final store = HostSettingsStore(
      _HostStore(adminAccess: adminAccess),
      () => const Stream.empty(),
    );
    addTearDown(store.dispose);
    final reports = _HostReports();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          launchRoleProvider.overrideWithValue(LaunchRole.mobile),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, remote),
          ),
          hostSettingsStoreProvider.overrideWithValue(store),
          linkedHostPostSessionProvider.overrideWithValue(reports),
          imagingRecordsProvider.overrideWith((ref) => _HostFrames()),
          sessionReviewControllerProvider(
            const SessionReviewScope.session(42),
          ).overrideWith(
            (ref) => throw StateError('no local review on a client'),
          ),
        ],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: sessionId,
              builder: (_, id, __) =>
                  NightReviewView(sessionId: id, workbench: workbench),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return reports;
  }

  testWidgets('an admin-linked phone shows the report the host built', (
    tester,
  ) async {
    final reports = await pumpLinked(tester, adminAccess: true);

    expect(reports.asked, [(sessionId: 42, recompute: false)]);
    expect(find.text('Rough night: the optics dewed over'), findsOneWidget);
    expect(find.text('Optics likely dewed over'), findsOneWidget);
    expect(find.text('Open this on the imaging host'), findsNothing);

    final again = find.widgetWithText(SkotiqButton, 'Analyze again');
    await tester.ensureVisible(again);
    await tester.tap(again);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(reports.asked.last, (sessionId: 42, recompute: true));
    expect(
      find.text('Analyzed again: dew took the second half'),
      findsOneWidget,
    );
  });

  testWidgets('a control-linked phone is told the report takes an admin link', (
    tester,
  ) async {
    final reports = await pumpLinked(tester, adminAccess: false);

    expect(find.text('The report takes an admin link'), findsOneWidget);
    expect(reports.asked, isEmpty);
  });

  testWidgets('the Workbench stays on the imaging host', (tester) async {
    final reports = await pumpLinked(
      tester,
      adminAccess: true,
      workbench: true,
    );

    expect(find.text('Open this on the imaging host'), findsOneWidget);
    expect(reports.asked, isEmpty);
  });

  testWidgets('another night on the same page reads that night', (
    tester,
  ) async {
    final night = ValueNotifier(42);
    final reports = await pumpLinked(tester, adminAccess: true, night: night);

    night.value = 43;
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(reports.asked.last, (sessionId: 43, recompute: false));
  });

  testWidgets('the host master, its curves and the growth are shown', (
    tester,
  ) async {
    final reports = await pumpLinked(tester, adminAccess: true);

    expect(reports.previews, [9], reason: 'the preview is asked for by id');
    expect(
        find.byKey(const ValueKey('linkedNightReport.hero')), findsOneWidget);
    final curve = tester.widget<ImprovementCurvePanel>(
      find.byType(ImprovementCurvePanel),
    );
    expect(curve.curve!.points.single.snr, 20);
    final growth =
        tester.widget<GrowthCurvePanel>(find.byType(GrowthCurvePanel));
    expect(growth.points.single.framesToDate, 12);
  });

  testWidgets('tapping a finding frame opens it in the saved-frame viewer', (
    tester,
  ) async {
    await pumpLinked(tester, adminAccess: true);

    final chip = find.text('sub 8');
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final viewer = tester.widget<SavedFrameViewer>(
      find.byType(SavedFrameViewer),
    );
    expect(viewer.frames.map((f) => f.frame.imageId), [7, 8]);
    expect(viewer.frames[viewer.initialIndex].frame.imageId, 8);
  });

  testWidgets('Analyze again shows it is running and says when nothing changed',
      (tester) async {
    final reports = await pumpLinked(tester, adminAccess: true);
    reports
      ..sameAgain = true
      ..recomputing = Completer<void>();

    final again = find.widgetWithText(SkotiqButton, 'Analyze again');
    await tester.ensureVisible(again);
    await tester.tap(again);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<SkotiqButton>(again).isLoading, isTrue);

    reports.recomputing!.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.widget<SkotiqButton>(again).isLoading, isFalse);
    expect(find.text('Analyzed again. Nothing changed.'), findsOneWidget);
    expect(find.text('Rough night: the optics dewed over'), findsOneWidget);
  });
}
