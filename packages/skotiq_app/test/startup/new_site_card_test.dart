import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/router/app_router.dart';
import 'package:skotiq_app/startup/new_site_card.dart';
import 'package:skotiq_core/services.dart' show NewSiteCandidate, NewSiteSource;
import 'package:skotiq_core/settings.dart' show AppSettingDefs;
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../harness/mock_database.dart' show inMemoryDatabaseOverride;

GoRouter _stubRouter() => GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('Dashboard')),
        ),
      ],
    );

/// A mount that reports a site 2 degrees from this computer's.
MountSiteReconciliation _comparison() => const MountSiteReconciliation(
      deviceId: 'ascom:NYX',
      deviceName: 'NYX-101',
      capabilities: bridge.MountSiteCapabilities(
        canReadSite: true,
        canWriteSite: true,
        canReadTime: true,
        canWriteTime: true,
      ),
      computerLatitudeDeg: 39.97,
      computerLongitudeDeg: -75.36,
      computerElevationM: 120,
      computerUtcSeconds: 1792800000,
      computerUtcOffsetHours: -4,
      mountLatitudeDeg: 41.97,
      mountLongitudeDeg: -75.36,
      mountElevationM: 120,
      mountUtcSeconds: 1792800000,
      mountUtcOffsetHours: -4,
    );

Future<ProviderContainer> _pump(WidgetTester tester) async {
  final router = _stubRouter();
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inMemoryDatabaseOverride(),
        appRouterProvider.overrideWithValue(router),
      ],
      child: MaterialApp.router(
        theme: SkotiqTheme.dark,
        routerConfig: router,
        builder: (context, child) => NewSiteListener(child: child!),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container =
      ProviderScope.containerOf(tester.element(find.text('Dashboard')));
  await tester.runAsync(() async {
    await container.read(appSettingsProvider.future);
    final settings = container.read(appSettingsProvider.notifier);
    await settings.updateLocation(
      latitude: 39.97,
      longitude: -75.36,
      elevation: 120,
    );
    await settings.set(AppSettingDefs.newSitePromptKm, 5.0);
  });
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
      'a mount 222 km from the stored site asks once, and the answer '
      'moves the site and marks the alignment stale', (tester) async {
    final container = await _pump(tester);

    container
        .read(pendingMountSiteReconciliationProvider.notifier)
        .raise(_comparison());
    await tester.pumpAndSettle();

    expect(find.text('New site?'), findsOneWidget);
    expect(
      find.textContaining('The mount puts the rig at 41.9700° N, '
          '75.3600° W, 222 km from the stored site.'),
      findsOneWidget,
    );
    expect(
      find.text('Update the stored site to this location and 120 m'),
      findsOneWidget,
    );

    // Leave the pages closed: this router has none.
    await tester.tap(find.byKey(const ValueKey('newSite.reviewHorizon')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('newSite.apply')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 50),
        ));
    await tester.pumpAndSettle();

    expect(find.text('New site?'), findsNothing);
    final site = container.read(appObserverLocationProvider)!;
    expect(site.latitude, closeTo(41.97, 1e-9));
    expect(container.read(siteMarkedNewAtProvider), isNotNull);

    // The same place again is not asked about.
    container.read(pendingMountSiteReconciliationProvider.notifier).clear();
    container
        .read(pendingMountSiteReconciliationProvider.notifier)
        .raise(_comparison());
    await tester.pumpAndSettle();
    expect(find.text('New site?'), findsNothing);
  });

  testWidgets('a site already moved here offers no update, and fits 420 px',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: const Scaffold(
          body: NewSiteCard(
            candidate: NewSiteCandidate(
              latitude: 41.97,
              longitude: -75.36,
              source: NewSiteSource.thisComputer,
              distanceKm: 222,
              storedIsCandidate: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.text('The site on this computer moved 222 km, to 41.9700° N, '
          '75.3600° W.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('newSite.updateSite')), findsNothing);
    expect(find.byKey(const ValueKey('newSite.markStale')), findsOneWidget);
  });
}
