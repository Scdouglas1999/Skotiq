// A linked phone shows the night report the imaging host builds for a
// session's Report tab; the Workbench stays on the host.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/analytics/history/night_views/review_view.dart';
import 'package:skotiq_app/screens/session_review/session_review_controller.dart';
import 'package:skotiq_core/backend.dart';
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

  @override
  Future<NightReport> getNightReport(
    int sessionId, {
    bool recompute = false,
  }) async {
    asked.add((sessionId: sessionId, recompute: recompute));
    return NightReport(
      sessionId: sessionId,
      score: 41,
      headline: recompute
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
}
