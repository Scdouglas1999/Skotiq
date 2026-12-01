import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/router/app_router.dart';
import 'package:skotiq_app/router/app_routes.dart';
import 'package:skotiq_app/router/analytics_route.dart';
import 'package:skotiq_app/router/darkroom_route.dart';
import 'package:skotiq_app/router/equipment_route.dart';
import 'package:skotiq_app/router/planner_route.dart';
import 'package:skotiq_app/router/sequencer_route.dart';
import 'package:skotiq_app/router/settings_sections.dart';
import 'package:skotiq_core/models.dart'
    show
        AppScreen,
        DarkroomDestination,
        Destination,
        FirstLightDestination,
        ScreenDestination,
        SettingsDestination,
        SettingsTopic,
        buildReadinessReport,
        kNextUseSteps;

import '../harness/mock_database.dart' show inMemoryDatabaseOverride;

/// Every GoRoute in the tree, depth-first, with its full path.
Iterable<(String, GoRoute)> _allRoutes(
  List<RouteBase> routes, [
  String parent = '',
]) sync* {
  for (final route in routes) {
    if (route is GoRoute) {
      final full =
          route.path.startsWith('/') ? route.path : '$parent/${route.path}';
      yield (full, route);
      yield* _allRoutes(route.routes, full);
    } else {
      yield* _allRoutes(route.routes, parent);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GoRouter router;
  setUp(() {
    final container =
        ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
    addTearDown(container.dispose);
    router = container.read(appRouterProvider);
  });

  /// Where the app's real router sends [location], redirects applied.
  Future<Uri> resolve(WidgetTester tester, String location) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final match = await router.configuration.redirect(
      context,
      router.configuration.findMatch(Uri.parse(location)),
      redirectHistory: [],
    );
    expect(match.isError, isFalse, reason: '$location matched no route');
    return match.uri;
  }

  group('old links still land', () {
    testWidgets('/planetarium carries the sky target to the Planetarium tab',
        (tester) async {
      final uri =
          await resolve(tester, '/planetarium?ra=10.5&dec=41.2&name=M31');
      expect(uri.path, '/planner');
      expect(PlannerTab.fromQuery(uri.queryParameters['tab']),
          PlannerTab.planetarium);
      final target = SkyTarget.fromQuery(uri.queryParameters)!;
      expect(target.raHours, 10.5);
      expect(target.decDegrees, 41.2);
      expect(target.name, 'M31');

      expect((await resolve(tester, '/planetarium')).toString(),
          '/planner?tab=planetarium');
    });

    testWidgets('/framing carries the sky target to the Framing tab',
        (tester) async {
      final uri = await resolve(tester, '/framing?ra=5.5&dec=-5.4&name=M42');
      expect(uri.path, '/planner');
      expect(uri.queryParameters['tab'], 'framing');
      expect(SkyTarget.fromQuery(uri.queryParameters)!.name, 'M42');
    });

    testWidgets('/science opens Analytics > Science on its old sub-tab',
        (tester) async {
      expect((await resolve(tester, '/science')).toString(),
          '/analytics?tab=science');
      for (final (word, view) in [
        ('workspace', ScienceTab.workspace),
        ('firstlight', ScienceTab.firstLight),
        ('discovery', ScienceTab.firstLight),
        ('alerts', ScienceTab.transients),
      ]) {
        final uri = await resolve(tester, '/science?tab=$word');
        expect(uri.queryParameters['tab'], 'science');
        expect(ScienceTab.fromQuery(uri.queryParameters['view']), view,
            reason: '/science?tab=$word');
      }
    });

    testWidgets('/transients opens the observing alerts', (tester) async {
      expect((await resolve(tester, '/transients')).toString(),
          '/analytics?tab=science&view=transients');
    });

    testWidgets('the Discover pillars open their view', (tester) async {
      expect((await resolve(tester, '/your-sky')).toString(),
          '/planner?tab=discover&view=yoursky');
      expect((await resolve(tester, '/constellation')).toString(),
          '/planner?tab=discover&view=constellation');
      expect((await resolve(tester, '/collaborative-sky')).toString(),
          '/planner?tab=discover&view=collaborative');
    });

    testWidgets('/tonight opens Plan > Best tonight', (tester) async {
      expect((await resolve(tester, '/tonight')).toString(),
          '/planner?tab=recommendation');
    });

    testWidgets('/scheduler and /diagnostics open their tabs', (tester) async {
      expect((await resolve(tester, '/scheduler')).toString(),
          '/planner?tab=targets');
      // The old Analytics tab and the old mosaic list are in Plan > Targets.
      expect((await resolve(tester, '/analytics?tab=projects')).toString(),
          '/planner?tab=targets');
      expect((await resolve(tester, '/mosaic')).toString(),
          '/planner?tab=targets&group=mosaics');
      expect((await resolve(tester, '/diagnostics')).toString(),
          '/analytics?tab=session&view=optics');
      // The dump page sits below the old path and is a page of its own.
      expect((await resolve(tester, '/diagnostics/dump')).toString(),
          '/diagnostics/dump');
    });

    testWidgets('the places History took in land on it', (tester) async {
      for (final (from, to) in [
        ('/sequencer?tab=history', '/analytics?tab=history'),
        ('/sequencer?tab=runs', '/analytics?tab=history'),
        ('/session-replay', '/analytics?tab=history'),
        ('/session-replay/12', '/analytics?tab=history&run=12&view=log'),
        ('/replay/7?name=M31', '/analytics?tab=history&run=7&view=log'),
        (
          '/session-review?session=3',
          '/analytics?tab=history&night=3&view=report'
        ),
        ('/session-review', '/analytics?tab=history'),
        ('/session-review?target=4', '/darkroom?tab=targets'),
        ('/analytics?tab=equipment', '/analytics?tab=history'),
        ('/analytics?tab=equipment-stats', '/analytics?tab=history'),
        ('/analytics?tab=diagnostics', '/analytics?tab=session&view=optics'),
      ]) {
        expect((await resolve(tester, from)).toString(), to, reason: from);
      }
    });

    testWidgets('old calibration settings open the Darkroom Calibration tab',
        (tester) async {
      for (final key in [
        'calibration',
        'dark-library',
        'calibration-library'
      ]) {
        final uri = await resolve(tester, '/settings?section=$key');
        expect(uri.path, '/darkroom', reason: key);
        expect(DarkroomRoute.fromUri(uri).tab, DarkroomTab.calibration);
      }
      expect((await resolve(tester, '/settings?section=imaging')).toString(),
          '/settings?section=imaging');
      expect((await resolve(tester, '/settings')).toString(), '/settings');
    });

    // Every address a screen that moved or merged once had. Each lands on a
    // route that draws a page, with query words that page reads.
    testWidgets('every old address lands on a live page', (tester) async {
      const oldAddresses = [
        '/tonight',
        '/scheduler',
        '/mosaic',
        '/analytics?tab=projects',
        '/analytics?tab=equipment',
        '/analytics?tab=diagnostics',
        '/session-review',
        '/session-review?session=3',
        '/session-review?target=4',
        '/session-replay',
        '/session-replay/4',
        '/replay/4',
        '/equipment?tab=optical-train',
        '/pairing',
        '/diagnostics',
        '/planetarium',
        '/framing',
        '/science',
        '/transients',
        '/your-sky',
        '/constellation',
        '/collaborative-sky',
        '/sequencer?tab=history',
        '/settings?section=calibration',
      ];
      for (final old in oldAddresses) {
        final landed = await resolve(tester, old);
        final route = AppRoute.of(landed.toString());
        expect(route, isNotNull, reason: '$old landed on no route');
        expect(route!.onlyRedirects, isFalse,
            reason: '$old stopped on $landed, which has no page');
        expect(_unresolved(landed.toString()), isNull, reason: old);
      }
      expect((await resolve(tester, '/pairing')).toString(),
          '/settings?section=remote-access');
      final optics = await resolve(tester, '/equipment?tab=optical-train');
      expect(EquipmentTab.fromQuery(optics.queryParameters['tab']),
          EquipmentTab.profiles);
    });

    testWidgets('every route with a page resolves to itself', (tester) async {
      for (final route in AppRoute.values) {
        if (route.onlyRedirects) continue;
        final location = route.path.replaceAll(RegExp(r':\w+'), '7');
        expect(AppRoute.of((await resolve(tester, location)).toString()), route,
            reason: location);
      }
    });
  });

  group('typed queries read back what they write', () {
    test('Plan tabs and Discover views', () {
      for (final tab in PlannerTab.values) {
        final uri = Uri.parse(AppRoutes.planner(tab: tab));
        expect(PlannerTab.fromQuery(uri.queryParameters['tab']), tab);
      }
      for (final view in DiscoverView.values) {
        final uri =
            Uri.parse(AppRoutes.planner(tab: PlannerTab.discover, view: view));
        expect(DiscoverView.fromQuery(uri.queryParameters['view']), view);
      }
      expect(
          AppRoutes.planner(tab: PlannerTab.targets), '/planner?tab=targets');
      expect(AppRoutes.planTargets(group: '7', target: 3),
          '/planner?tab=targets&group=7&target=3');
      // Words older links used.
      expect(PlannerTab.fromQuery('scheduler'), PlannerTab.targets);
      expect(PlannerTab.fromQuery('WEEK'), PlannerTab.targets);
      expect(PlannerTab.fromQuery('campaigns'), PlannerTab.targets);
      expect(PlannerTab.fromQuery('projects'), PlannerTab.targets);
      expect(PlannerTab.fromQuery('your-sky'), PlannerTab.discover);
      expect(DiscoverView.fromQuery('collab'), DiscoverView.collaborative);
      expect(PlannerTab.fromQuery('not-a-tab'), isNull);
      expect(PlannerTab.fromQuery(null), isNull);
    });

    test('Analytics tabs and Science views', () {
      for (final tab in AnalyticsTab.values) {
        final uri = Uri.parse(AppRoutes.analytics(tab: tab));
        expect(AnalyticsTab.fromQuery(uri.queryParameters['tab']), tab);
      }
      for (final view in ScienceTab.values) {
        final uri = Uri.parse(
            AppRoutes.analytics(tab: AnalyticsTab.science, scienceView: view));
        expect(ScienceTab.fromQuery(uri.queryParameters['view']), view);
      }
      expect(ScienceTab.fromQuery('first_light'), ScienceTab.firstLight);
      for (final view in NightView.values) {
        final uri =
            Uri.parse(AppRoutes.night(const NightRef.session(4), view: view));
        expect(NightView.fromQuery(uri.queryParameters['view']), view);
        expect(
            NightRef.fromQuery(uri.queryParameters), const NightRef.session(4));
      }
      expect(
          NightRef.fromQuery(Uri.parse(AppRoutes.night(const NightRef.run(9)))
              .queryParameters),
          const NightRef.run(9));
      expect(AppRoutes.history(sequenceId: 5),
          '/analytics?tab=history&sequence=5');
      expect(AppRoutes.sessionOptics(), '/analytics?tab=session&view=optics');
    });

    test('Sequencer tabs', () {
      for (final tab in SequencerTab.values) {
        final uri = Uri.parse(AppRoutes.sequencer(tab: tab));
        expect(SequencerTab.fromQuery(uri.queryParameters['tab']), tab);
      }
      expect(SequencerTab.fromQuery('RUNS'), isNull);
      expect(SequencerTab.namesHistory('RUNS'), isTrue);
      expect(SequencerTab.fromQuery('library'), SequencerTab.sequences);
      expect(SequencerTab.fromQuery('made-up'), isNull);
    });

    test('Settings sections', () {
      for (final section in SettingsSectionId.values) {
        final uri = Uri.parse(AppRoutes.settings(section));
        expect(
            SettingsSectionId.resolve(uri.queryParameters['section']), section);
      }
      expect(AppRoutes.settings(), '/settings');
    });

    test('a sky target', () {
      const target = SkyTarget(raHours: 13.5, decDegrees: 47.2, name: ' M51 ');
      final read = SkyTarget.fromQuery(
          Uri.parse(AppRoutes.skyAt(target)).queryParameters)!;
      expect(read.raHours, 13.5);
      expect(read.decDegrees, 47.2);
      expect(read.name, 'M51');
      expect(
        Uri.parse(AppRoutes.framingAt(
                const SkyTarget(raHours: 1, decDegrees: 2, name: '  ')))
            .queryParameters
            .containsKey('name'),
        isFalse,
      );
      // A link that names no real position is a broken link, not a nearby one.
      for (final query in [
        <String, String>{},
        {'ra': '13.5'},
        {'ra': 'M51', 'dec': '47.2'},
        {'ra': '24', 'dec': '47.2'},
        {'ra': '-0.1', 'dec': '47.2'},
        {'ra': '13.5', 'dec': '90.1'},
      ]) {
        expect(SkyTarget.fromQuery(query), isNull, reason: '$query');
      }
      expect(SkyTarget.fromQuery({'ra': '0', 'dec': '-90'}), isNotNull);
    });

    test('ids and the first-light flow', () {
      expect(AppRoutes.stackResult(9), '/stack-result?id=9');
      expect(AppRoutes.sessionReviewOfSession(3), '/session-review?session=3');
      expect(AppRoutes.mosaicProject(7), '/mosaic/7');
      expect(AppRoutes.imagingPreview('a/b c'), '/imaging/preview/a%2Fb%20c');

      expect(
          AppRoutes.asksForFirstLight(
              Uri.parse(AppRoutes.imaging(firstLight: true))),
          isTrue);
      expect(
          AppRoutes.asksForFirstLight(Uri.parse(AppRoutes.imaging())), isFalse);
    });
  });

  group('the table', () {
    test('the router registers exactly the table, nested as declared', () {
      final registered = {
        for (final (path, route) in _allRoutes(router.configuration.routes))
          path: route,
      };
      expect(registered.keys.toSet(),
          {for (final route in AppRoute.values) route.path});
      for (final route in AppRoute.values) {
        final goRoute = registered[route.path]!;
        final hasPage = goRoute.builder != null || goRoute.pageBuilder != null;
        expect(hasPage, !route.onlyRedirects,
            reason: '${route.path}: a redirect-only path has no page, and '
                'every other path has one');
      }
    });

    test('paths are unique and children sit below their parent', () {
      expect({for (final r in AppRoute.values) r.path}.length,
          AppRoute.values.length);
      for (final route in AppRoute.values) {
        expect(route.path, startsWith('/'));
        final parent = route.parent;
        if (parent != null) {
          expect(route.path, startsWith('${parent.path}/'));
        }
      }
    });

    test('every listed route can be drawn', () {
      for (final route in AppRoute.values) {
        if (route.group == null && !route.palette) continue;
        expect(route.icon, isNotNull, reason: route.path);
        expect(route.label, isNotNull, reason: route.path);
      }
    });

    test('a location resolves to its route', () {
      expect(AppRoute.of('/imaging/preview/42?x=1'), AppRoute.imagingPreview);
      expect(AppRoute.of('/mosaic/7'), AppRoute.mosaicProject);
      expect(AppRoute.of('/session-review?session=3'), AppRoute.sessionReview);
      expect(AppRoute.of('/planner/queue'), AppRoute.planner);
      expect(AppRoute.of('/planner-archive'), isNull);
      expect(AppRoute.of('/'), isNull);

      expect(AppRoute.imaging.contains('/imaging/preview/42'), isTrue);
      expect(AppRoute.settings.contains('/settings/plate-solving'), isTrue);
      expect(AppRoute.tonight.contains('/tonight'), isFalse);
    });

    test('smart notifications see the screen on show', () {
      for (final (location, screen) in [
        ('/dashboard', AppScreen.dashboard),
        ('/imaging/preview/4', AppScreen.imaging),
        ('/darkroom?master=3', AppScreen.darkroom),
        ('/settings/plate-solving', AppScreen.plateSolving),
        ('/diagnostics/dump', AppScreen.diagnostics),
        ('/session-review?session=1', null),
      ]) {
        expect(AppRoute.of(location)!.screen, screen, reason: location);
      }
    });

    test('every place a core model names lands on a route', () {
      final allFailing = buildReadinessReport(
        cameraConnected: false,
        mountConnected: false,
        hasProfile: true,
        locationSet: false,
        outputPathSet: false,
        plateSolverReady: false,
        darkLibraryHasCoverage: false,
        focusKnown: false,
        hasActiveProfile: true,
        assignedProfileDeviceCount: 3,
        otherAssignedProfileDeviceCount: 1,
        offlineProfileDevices: const ['Focuser'],
      );
      final destinations = <Destination>[
        for (final screen in AppScreen.values) ScreenDestination(screen),
        for (final topic in SettingsTopic.values) SettingsDestination(topic),
        const FirstLightDestination(),
        const DarkroomDestination.target('NGC 891'),
        const DarkroomDestination.framingCheck('NGC 891'),
        const DarkroomDestination.activity(),
        for (final step in kNextUseSteps) step.destination,
        for (final item in allFailing.items)
          if (item.fix case final fix?) fix,
      ];
      for (final destination in destinations) {
        final location = AppRoutes.locationOf(destination);
        expect(_unresolved(location), isNull, reason: '$destination');
      }
    });

    test('a screen a core model names is the screen its location shows', () {
      for (final screen in AppScreen.values) {
        final location = AppRoutes.locationOf(ScreenDestination(screen));
        expect(AppRoute.screenAt(Uri.parse(location)), screen,
            reason: location);
      }
    });

    test('a core place opens what it names', () {
      DarkroomRoute darkroomAt(Destination destination) =>
          DarkroomRoute.fromUri(Uri.parse(AppRoutes.locationOf(destination)));
      expect(
        darkroomAt(const DarkroomDestination.target('NGC 891')),
        const DarkroomRoute(target: 'NGC 891'),
      );
      expect(
        darkroomAt(const DarkroomDestination.framingCheck('NGC 891')),
        const DarkroomRoute(
          target: 'NGC 891',
          view: DarkroomTargetView.framing,
        ),
      );
      expect(
        darkroomAt(const DarkroomDestination.activity()),
        const DarkroomRoute(tab: DarkroomTab.activity),
      );
      expect(
        AppRoutes.asksForFirstLight(
          Uri.parse(AppRoutes.locationOf(const FirstLightDestination())),
        ),
        isTrue,
      );
      expect(
        AppRoutes.locationOf(
          const SettingsDestination(SettingsTopic.plateSolving),
        ),
        AppRoutes.settings(SettingsSectionId.plateSolving),
      );
      expect(
        AppRoutes.locationOf(const ScreenDestination(AppScreen.plateSolving)),
        AppRoute.plateSolvingSettings.path,
      );
    });

    test('a link to no route, or with a word no tab answers to, is caught', () {
      expect(_unresolved('/planner?tab=scheduler'), isNull);
      expect(_unresolved('/framing'), isNull);
      expect(_unresolved('/settings/plate-solving'), isNull);
      expect(_unresolved('/planner/queue'), contains('no route'));
      expect(_unresolved('/planner?tab=shedule'), contains('tab=shedule'));
      expect(_unresolved('/settings?section=nope'), contains('section=nope'));
      expect(_unresolved('/equipment?tab=cameras'), contains('tab=cameras'));
      expect(_unresolved('/darkroom?tab=library'), contains('tab=library'));
    });
  });
}

/// What stops [location] from landing where it says, or null when it lands:
/// its path must be a route of the table (following the table's redirects),
/// and every tab, view or section word in its query must name one.
String? _unresolved(String location) {
  var uri = Uri.parse(location);
  for (var hop = 0; hop < 5; hop++) {
    final route = AppRoute.of(uri.toString());
    if (route == null || !_isExactly(route, uri)) {
      return 'no route at ${uri.path}';
    }
    for (final MapEntry(key: name, value: word)
        in uri.queryParameters.entries) {
      final names = route.queryChoices[name];
      if (names == null) {
        // Only the words that pick a tab are checked on routes that have
        // none; ids and names are free text.
        if (name == 'tab' || name == 'view' || name == 'section') {
          return '$name=$word on ${route.path}, which reads no $name';
        }
      } else if (!names(word)) {
        return '$name=$word is not a $name of ${route.path}';
      }
    }
    final next = route.redirect(uri);
    if (next == null) return null;
    uri = Uri.parse(next);
  }
  return 'redirect loop at $location';
}

/// Whether [uri]'s path is [route]'s own path rather than something below it.
bool _isExactly(AppRoute route, Uri uri) {
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  final pattern = route.path.split('/').where((s) => s.isNotEmpty).toList();
  return segments.length == pattern.length;
}
