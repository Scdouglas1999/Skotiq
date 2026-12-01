import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_core/providers.dart' show currentScreenProvider;

import '../screens/shell/app_shell.dart';
import '../screens/night_control/night_control_screen.dart';
import 'equipment_route.dart';
import '../screens/equipment/equipment_screen.dart';
import '../screens/imaging/imaging_screen.dart';
import '../screens/guiding/guiding_screen.dart';
import '../screens/sequencer/sequencer_screen.dart';
import '../screens/analytics/analytics_screen.dart';
import 'sequencer_route.dart' show SequencerTab;
import 'darkroom_route.dart' show DarkroomRoute;
import '../screens/darkroom/darkroom_screen.dart';
import '../screens/stack_result/stack_result_screen.dart';
import '../screens/flat_wizard/flat_wizard_screen.dart';
import '../screens/discover/mosaic/mosaic_project_screen.dart';
import '../screens/weather/weather_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/settings/plate_solving_settings_screen.dart';
import '../screens/polar_alignment/polar_alignment_screen.dart';
import '../screens/planner/planner_screen.dart';
import '../screens/planner/plan_tab_views.dart';
import '../screens/framing/framing_screen.dart';
import '../screens/planetarium/planetarium_screen.dart';
import '../screens/discover/your_sky/your_sky_screen.dart';
import '../screens/discover/constellation/constellation_screen.dart';
import '../screens/discover/collaborative_sky/collaborative_sky_screen.dart';
import '../screens/diagnostics/diagnostic_dump_screen.dart';
import '../screens/night_control/first_night_entry.dart';
import '../screens/onboarding/onboarding_screen.dart';
import '../screens/first_light/first_light_launcher.dart';
import '../app_frame.dart' show skotiqNavigatorObservers;

import 'app_routes.dart';
import 'query_word.dart';
import 'page_transitions.dart';
import 'place_bound_pages.dart';
import 'route_not_found_screen.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  late final GoRouter router;
  final placeBound = PlaceBoundPages(
    () => router.routeInformationProvider.value.uri.toString(),
  );
  router = GoRouter(
    initialLocation: AppRoute.tonight.path,
    observers: skotiqNavigatorObservers(),
    routes: [
      for (final route in _childrenOf(null, inShell: false)) _goRoute(route),
      ShellRoute(
        // Sheets and menus opened inside the shell use its navigator.
        observers: [...skotiqNavigatorObservers(), placeBound],
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          for (final route in _childrenOf(null, inShell: true)) _goRoute(route),
        ],
      ),
    ],
    // Inside the shell, so the rail and the window controls stay.
    errorBuilder: (context, state) => AppShell(
      child: RouteNotFoundScreen(location: state.uri.toString()),
    ),
  );
  placeBound.follow(router);
  ref.onDispose(publishScreenShown(
    router,
    (screen) => ref.read(currentScreenProvider.notifier).state = screen,
  ));
  return router;
});

Iterable<AppRoute> _childrenOf(AppRoute? parent, {required bool inShell}) =>
    AppRoute.values
        .where((route) => route.parent == parent && route.inShell == inShell);

GoRoute _goRoute(AppRoute route) {
  final parent = route.parent;
  final hasPage = !route.onlyRedirects;
  return GoRoute(
    path: parent == null
        ? route.path
        : route.path.substring(parent.path.length + 1),
    redirect: (context, state) => route.redirect(state.uri),
    // Outside the shell the platform's own page transition plays.
    builder: hasPage && !route.inShell
        ? (context, state) => _screen(route, state)
        : null,
    pageBuilder: !hasPage || !route.inShell
        ? null
        : (context, state) => CustomTransitionPage(
              child: _screen(route, state),
              transitionsBuilder: route == AppRoute.settings
                  ? PageTransitions.scaleFadeTransition
                  : PageTransitions.slideFadeTransition,
              transitionDuration: Duration(
                  milliseconds: route == AppRoute.firstNightWizard ? 200 : 300),
            ),
    routes: [
      for (final child in _childrenOf(route, inShell: route.inShell))
        _goRoute(child),
    ],
  );
}

/// An id that can never match an autoincrement row. A deep link whose id is
/// missing or not a number opens the screen on it, so the screen says the row
/// was not found instead of the link failing silently or crashing.
const int _noSuchRow = -1;

int _id(String? raw) => int.tryParse(raw ?? '') ?? _noSuchRow;

Widget _screen(AppRoute route, GoRouterState state) {
  final query = state.uri.queryParameters;
  return switch (route) {
    AppRoute.tonight => const NightControlScreen(),
    // `?firstLight=1` (sent after onboarding) opens the first-light flow once
    // on arrival; the launcher is inert without it.
    AppRoute.imaging => const FirstLightQueryLauncher(child: ImagingScreen()),
    AppRoute.imagingPreview => const ImagingScreen(),
    AppRoute.sequencer =>
      SequencerScreen(initialTab: SequencerTab.fromQuery(query['tab'])),
    AppRoute.guiding => const GuidingScreen(),
    AppRoute.planner => PlannerScreen(
        tabViews: planTabViews,
        initialTab: PlannerTab.fromQuery(query['tab']),
        initialGroup: query['group'],
        initialTargetId: int.tryParse(query['target'] ?? ''),
        initialDiscoverView: DiscoverView.fromQuery(query['view']),
      ),
    AppRoute.equipment =>
      EquipmentScreen(requestedTab: EquipmentTab.fromQuery(query['tab'])),
    AppRoute.flatWizard => const FlatWizardScreen(),
    AppRoute.weather => const WeatherScreen(),
    AppRoute.darkroom => DarkroomScreen.route(DarkroomRoute.fromUri(state.uri)),
    AppRoute.analytics => AnalyticsScreen(
        initialTab: AnalyticsTab.fromQuery(query['tab']),
        initialScienceView: ScienceTab.fromQuery(query['view']),
        initialSessionView: SessionView.fromQuery(query['view']),
        night: NightRef.fromQuery(query),
        nightView: NightView.fromQuery(query['view']),
        historySequenceId: readQueryInt(query['sequence']),
      ),
    // `?section=<key>` opens that section; an unknown or missing key opens
    // the first one.
    // `&row=<title>` also marks that row.
    AppRoute.settings => SettingsScreen(
        initialSection: SettingsSectionId.resolve(query['section']),
        initialRow: query[AppRoutes.settingsRowParam],
      ),
    AppRoute.plateSolvingSettings => const PlateSolvingSettingsScreen(),
    AppRoute.polarAlignment => const PolarAlignmentScreen(),
    AppRoute.mosaicProject =>
      MosaicProjectScreen(projectId: _id(state.pathParameters['id'])),
    AppRoute.diagnosticsDump => const DiagnosticDumpScreen(),
    AppRoute.stackResult => StackResultScreen(resultId: _id(query['id'])),
    // Renders Tonight with the wizard open over it; closing the wizard
    // returns to Tonight.
    AppRoute.firstNightWizard => const FirstNightEntry(),
    AppRoute.onboarding => const OnboardingScreen(),
    AppRoute.planetarium ||
    AppRoute.framing ||
    AppRoute.science ||
    AppRoute.transients ||
    AppRoute.yourSky ||
    AppRoute.constellation ||
    AppRoute.collaborativeSky ||
    AppRoute.scheduler ||
    AppRoute.bestTonight ||
    AppRoute.mosaicProjects ||
    AppRoute.diagnostics ||
    AppRoute.sessionReplay ||
    AppRoute.sessionReplayRun ||
    AppRoute.sessionReview ||
    AppRoute.replay ||
    AppRoute.pairing =>
      throw StateError('$route only redirects and has no page'),
  };
}

/// The views other features lend the Plan destination as tabs.
const planTabViews = PlanTabViews(
  framing: _planFraming,
  planetarium: _planPlanetarium,
  discover: _planDiscover,
  refreshDiscover: _refreshPlanDiscover,
);

Widget _planFraming() => const FramingView();

Widget _planPlanetarium() => const PlanetariumView();

Widget _planDiscover(DiscoverView view) => switch (view) {
      DiscoverView.yourSky => const YourSkyView(),
      DiscoverView.constellation => const ConstellationView(),
      DiscoverView.collaborative => const CollaborativeSkyView(),
    };

void _refreshPlanDiscover(DiscoverView view, WidgetRef ref) {
  switch (view) {
    case DiscoverView.yourSky:
      YourSkyView.refreshYourSky(ref);
    case DiscoverView.constellation:
      ConstellationView.refreshConstellation(ref);
    case DiscoverView.collaborative:
      CollaborativeSkyView.refreshCollaborativeSky(ref);
  }
}
