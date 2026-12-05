/// Every place the app can show, declared once.
///
/// The router, the rail and phone bar, the command palette, the help menu,
/// the tours and every in-app link read their paths from [AppRoute] and build
/// their locations with [AppRoutes], so a path or a query parameter name is
/// written in this file and nowhere else.
library;

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/models.dart'
    show
        AppScreen,
        DarkroomDestination,
        Destination,
        FirstLightDestination,
        ScreenDestination,
        SettingsDestination,
        SettingsTopic;
import 'package:skotiq_core/utils.dart' show DeviceTraits;

import '../localization/skotiq_localizations.dart';
import 'analytics_route.dart';
import 'darkroom_route.dart';
import 'equipment_route.dart';
import 'planner_route.dart';
import 'query_word.dart';
import 'sequencer_route.dart';
import 'settings_sections.dart';

/// The rail's groups, top to bottom in the order a night runs: Tonight alone,
/// then the three things an operator does with this app.
///
/// The rail is grouped rather than one flat list, because a flat list makes
/// "Weather" and "Guiding" look like peers of equal weight when one is a
/// thing you check before you start and the other is a thing you watch while
/// running. [home] has no heading: Tonight answers "what is happening" at any
/// hour and belongs to no one stage.
enum ShellNavGroup { home, prepare, observe, review }

/// Floating shell surfaces a screen can carry itself, so the shell leaves its
/// own copy off that screen.
enum ShellOverlay {
  /// Pause, stop and skip for a running sequence.
  runControls,

  /// Autofocus progress.
  autofocus,

  /// The live polar alignment frame and its Stop.
  polarAlignmentRun,
}

/// A route's name as the operator reads it.
sealed class RouteLabel {
  const RouteLabel();

  String of(SkotiqLocalizations l10n);
}

/// A name from the translation table.
final class TranslatedLabel extends RouteLabel {
  const TranslatedLabel(this.key);

  final String key;

  @override
  String of(SkotiqLocalizations l10n) => l10n.text(key);
}

/// A name the screen itself shows in English only.
final class EnglishLabel extends RouteLabel {
  const EnglishLabel(this.text);

  final String text;

  @override
  String of(SkotiqLocalizations l10n) => text;
}

/// Every route, one declaration each.
///
/// The rail destinations come first, in rail order; the palette lists the
/// rail and then every route marked [palette], in declaration order. Many of
/// the rest only redirect (see [redirect]): each path once was a screen of
/// its own and stays so old links, notifications and docs still land.
enum AppRoute {
  tonight(
    '/dashboard',
    label: TranslatedLabel('navTonight'),
    icon: LucideIcons.moonStar,
    group: ShellNavGroup.home,
    screen: AppScreen.dashboard,
    showsItself: {ShellOverlay.runControls, ShellOverlay.autofocus},
  ),
  planner(
    '/planner',
    label: TranslatedLabel('navPlan'),
    icon: LucideIcons.compass,
    group: ShellNavGroup.prepare,
    screen: AppScreen.planner,
  ),
  equipment(
    '/equipment',
    label: TranslatedLabel('navEquipment'),
    icon: LucideIcons.plug,
    group: ShellNavGroup.prepare,
    screen: AppScreen.equipment,
  ),
  weather(
    '/weather',
    label: TranslatedLabel('navWeather'),
    icon: LucideIcons.cloudSun,
    group: ShellNavGroup.prepare,
    screen: AppScreen.weather,
  ),
  sequencer(
    '/sequencer',
    label: TranslatedLabel('navSequencer'),
    shortLabel: TranslatedLabel('navSequencerShort'),
    icon: LucideIcons.listOrdered,
    group: ShellNavGroup.observe,
    screen: AppScreen.sequencer,
    showsItself: {ShellOverlay.runControls},
  ),
  imaging(
    '/imaging',
    label: TranslatedLabel('navImaging'),
    shortLabel: TranslatedLabel('navImagingShort'),
    icon: LucideIcons.camera,
    group: ShellNavGroup.observe,
    screen: AppScreen.imaging,
  ),
  guiding(
    '/guiding',
    label: TranslatedLabel('navGuiding'),
    shortLabel: TranslatedLabel('navGuidingShort'),
    icon: LucideIcons.crosshair,
    group: ShellNavGroup.observe,
    screen: AppScreen.guiding,
  ),
  analytics(
    '/analytics',
    label: TranslatedLabel('navAnalytics'),
    icon: LucideIcons.barChart3,
    group: ShellNavGroup.review,
    screen: AppScreen.analytics,
  ),
  darkroom(
    '/darkroom',
    label: TranslatedLabel('navDarkroom'),
    icon: LucideIcons.aperture,
    group: ShellNavGroup.review,
    screen: AppScreen.darkroom,
    needsNativeLibrary: true,
  ),

  settings(
    '/settings',
    label: TranslatedLabel('settingsTitle'),
    icon: LucideIcons.settings,
    palette: true,
    screen: AppScreen.settings,
  ),
  plateSolvingSettings('/settings/plate-solving',
      screen: AppScreen.plateSolving),
  polarAlignment(
    '/polar-alignment',
    label: EnglishLabel('Polar alignment'),
    icon: LucideIcons.rotate3d,
    palette: true,
    keywords: ['polar', 'align', 'drift', 'tppa'],
    showsItself: {ShellOverlay.polarAlignmentRun},
  ),

  /// A tool, not a place: reached from Tonight's setup strip and After the
  /// run, Imaging's calibration section, Darkroom > Calibration and the
  /// palette.
  flatWizard(
    '/flat-wizard',
    label: TranslatedLabel('navFlatWizard'),
    icon: LucideIcons.sun,
    palette: true,
    keywords: [
      'flat',
      'flats',
      'take flats',
      'flat frames',
      'dawn flats',
      'calibration',
      'wizard',
    ],
    screen: AppScreen.flatWizard,
  ),

  /// Forwards to Plan > Best tonight, and is how the palette finds it.
  bestTonight(
    '/tonight',
    label: TranslatedLabel('plannerTabTonight'),
    icon: LucideIcons.sparkles,
    palette: true,
    keywords: [
      'image tonight',
      'one tap',
      'best',
      'recommend',
      'what to image',
      'automatic',
    ],
  ),

  /// Analytics > History under the names people search for. The old replay
  /// paths land on the night they named.
  sessionReplay(
    '/session-replay',
    label: EnglishLabel('History'),
    icon: LucideIcons.history,
    palette: true,
    keywords: ['replay', 'history', 'past', 'night', 'run', 'timeline'],
  ),
  sessionReplayRun('/session-replay/:runId'),

  /// The old address of a night's report; see [redirect].
  sessionReview('/session-review'),
  mosaicProjects(
    '/mosaic',
    label: EnglishLabel('Mosaic'),
    icon: LucideIcons.layoutGrid,
    palette: true,
    keywords: ['mosaic', 'panel', 'tile'],
  ),
  mosaicProject('/mosaic/:id'),

  /// Paired phones and tablets live in Settings > Remote access.
  pairing('/pairing'),

  /// Analytics > Diagnostics. Listed in the palette under its own name.
  diagnostics(
    '/diagnostics',
    label: TranslatedLabel('analyticsDiagnostics'),
    icon: LucideIcons.stethoscope,
    palette: true,
    keywords: ['diagnostics', 'logs', 'dump', 'support'],
    screen: AppScreen.diagnostics,
  ),

  /// The bug-report bundle. Not under /settings so support links can reach it
  /// directly.
  diagnosticsDump('/diagnostics/dump', screen: AppScreen.diagnostics),

  /// `image_ready` notification taps.
  imagingPreview('/imaging/preview/:imageId', screen: AppScreen.imaging),

  /// One Stack-and-Share result (`?id=`).
  stackResult('/stack-result'),

  /// The decision scrubber for one run, now the night's Log.
  replay('/replay/:runId'),

  /// Opens the first-night walkthrough over Tonight.
  firstNightWizard('/tutorial/first-night'),

  /// First-run equipment setup, outside the shell so the rail does not
  /// distract a new user.
  onboarding('/onboarding', inShell: false),

  planetarium(
    '/planetarium',
    label: TranslatedLabel('plannerTabPlanetarium'),
    icon: LucideIcons.globe,
    palette: true,
    keywords: ['sky', 'chart', 'star map', 'atlas'],
  ),
  framing(
    '/framing',
    label: TranslatedLabel('plannerTabFraming'),
    icon: LucideIcons.crop,
    palette: true,
    keywords: ['frame', 'fov', 'field of view', 'rotation', 'composition'],
  ),
  science('/science'),
  transients('/transients'),
  yourSky('/your-sky'),
  constellation('/constellation'),
  collaborativeSky('/collaborative-sky'),

  /// Forwards to Plan > Targets, and is how the palette finds it.
  scheduler(
    '/scheduler',
    label: EnglishLabel('Targets'),
    icon: LucideIcons.target,
    palette: true,
    keywords: [
      'targets',
      'autopilot',
      'schedule',
      'queue',
      'project',
      'group',
      'campaign',
      'progress',
      'goals',
    ],
  );

  const AppRoute(
    this.path, {
    this.label,
    this.shortLabel,
    this.icon,
    this.group,
    this.palette = false,
    this.keywords = const [],
    this.screen,
    this.showsItself = const {},
    this.inShell = true,
    this.needsNativeLibrary = false,
  });

  /// The full path, with `:name` for a path parameter.
  final String path;

  final RouteLabel? label;

  /// The phone bottom bar's shorter form of [label].
  final RouteLabel? shortLabel;

  final IconData? icon;

  /// The rail group this route is listed under; null when it is not on the
  /// rail.
  final ShellNavGroup? group;

  /// Whether the command palette lists it. Rail destinations always are.
  final bool palette;

  /// Extra words the palette matches it by.
  final List<String> keywords;

  /// The screen this route shows, or null for a page that is none of
  /// [AppScreen]. Plan's tabs are screens of their own; see [screenAt].
  final AppScreen? screen;

  final Set<ShellOverlay> showsItself;

  /// False only for screens that bring their own scaffold and must not sit
  /// inside the app shell.
  final bool inShell;

  /// The screen works only where the native library is loaded (it edits on
  /// the imaging computer); menus leave it out on a phone.
  final bool needsNativeLibrary;

  /// Whether a menu on this device lists the screen.
  bool get listedOnThisDevice =>
      !needsNativeLibrary || DeviceTraits.current.nativeLibrary;

  /// The route this one is nested under in the router, so going back from it
  /// lands on the parent.
  AppRoute? get parent => switch (this) {
        imagingPreview => imaging,
        plateSolvingSettings => settings,
        _ => null,
      };

  /// The rail destination lit while this route is on screen, or null to light
  /// nothing. A lit rail item is a statement about where the operator is, so
  /// a route that no destination hosts lights none rather than a plausible
  /// one.
  AppRoute? get railHost => switch (this) {
        _ when group != null => this,
        imagingPreview => imaging,
        polarAlignment || flatWizard => imaging,
        stackResult => darkroom,
        mosaicProjects || mosaicProject => planner,
        _ => null,
      };

  /// A setup tool opened over another screen. While it is open the rail
  /// keeps lighting the screen it was opened from, the one closing it
  /// returns to; opened on its own it lights its [railHost].
  bool get opensOverOrigin => switch (this) {
        polarAlignment || flatWizard => true,
        _ => false,
      };

  /// Whether this path only forwards to another location.
  bool get onlyRedirects => switch (this) {
        planetarium ||
        framing ||
        science ||
        transients ||
        yourSky ||
        constellation ||
        collaborativeSky ||
        scheduler ||
        bestTonight ||
        mosaicProjects ||
        diagnostics ||
        sessionReplay ||
        sessionReplayRun ||
        sessionReview ||
        replay ||
        pairing =>
          true,
        _ => false,
      };

  /// Where a request for [uri] on this route goes instead, or null to show
  /// the route itself.
  String? redirect(Uri uri) {
    final q = uri.queryParameters;
    return switch (this) {
      // The sky hand-off query (`?ra=&dec=&name=`) travels on to the tab.
      planetarium => _withQuery(
          AppRoutes.planner(tab: PlannerTab.planetarium), q,
          drop: 'tab'),
      framing =>
        _withQuery(AppRoutes.planner(tab: PlannerTab.framing), q, drop: 'tab'),
      // Science's own `?tab=` names what is now the Science view.
      science => AppRoutes.analytics(
          tab: AnalyticsTab.science,
          scienceView: ScienceTab.fromQuery(q['tab']),
        ),
      transients => AppRoutes.observingAlerts(),
      yourSky =>
        AppRoutes.planner(tab: PlannerTab.discover, view: DiscoverView.yourSky),
      constellation => AppRoutes.planner(
          tab: PlannerTab.discover, view: DiscoverView.constellation),
      collaborativeSky => AppRoutes.planner(
          tab: PlannerTab.discover, view: DiscoverView.collaborative),
      scheduler => AppRoutes.planner(tab: PlannerTab.targets),
      bestTonight => AppRoutes.planner(tab: PlannerTab.recommendation),
      mosaicProjects => AppRoutes.planTargets(group: plannerMosaicsGroupWord),
      diagnostics => AppRoutes.sessionOptics(),
      // Tabs that merged into other places keep their old words working.
      analytics => switch (q['tab']?.trim().toLowerCase()) {
          // Per-target progress moved to Plan > Targets.
          'projects' => AppRoutes.planner(tab: PlannerTab.targets),
          'equipment' ||
          'equipment-stats' ||
          'equipmentstats' =>
            AppRoutes.history(),
          'diagnostics' => AppRoutes.sessionOptics(),
          _ => null,
        },
      sequencer =>
        SequencerTab.namesHistory(q['tab']) ? AppRoutes.history() : null,
      sessionReplay => AppRoutes.history(),
      sessionReplayRun || replay => switch (int.tryParse(
          uri.pathSegments.last,
        )) {
          final int runId =>
            AppRoutes.night(NightRef.run(runId), view: NightView.log),
          null => AppRoutes.history(),
        },
      // A target-wide review has no night to open; the Darkroom lists the
      // target's nights.
      sessionReview => switch (readQueryInt(q['session'])) {
          final int sessionId => AppRoutes.night(
              NightRef.session(sessionId),
              view: NightView.report,
            ),
          null => q.containsKey('target')
              ? AppRoutes.darkroom(const DarkroomRoute())
              : AppRoutes.history(),
        },
      pairing => AppRoutes.settings(SettingsSectionId.remoteAccess),
      // The calibration pages moved to the Darkroom's Calibration tab.
      settings =>
        SettingsSectionId.resolve(q['section']) == SettingsSectionId.calibration
            ? AppRoutes.darkroom(
                const DarkroomRoute(tab: DarkroomTab.calibration))
            : null,
      _ => null,
    };
  }

  /// The query parameters that pick one of this route's tabs, views or
  /// sections, each with the test of whether a word names one. A word that
  /// fails it opens the route on its default instead, so a link carrying one
  /// is a broken link that still appears to work.
  Map<String, bool Function(String word)> get queryChoices => switch (this) {
        planner => {
            'tab': (word) => PlannerTab.fromQuery(word) != null,
            'view': (word) => DiscoverView.fromQuery(word) != null,
          },
        analytics => {
            'tab': (word) =>
                AnalyticsTab.fromQuery(word) != null ||
                const {
                  'equipment',
                  'equipment-stats',
                  'equipmentstats',
                  'diagnostics',
                }.contains(word.toLowerCase()),
            'view': (word) =>
                ScienceTab.fromQuery(word) != null ||
                SessionView.fromQuery(word) != null ||
                NightView.fromQuery(word) != null,
          },
        sequencer => {
            'tab': (word) =>
                SequencerTab.fromQuery(word) != null ||
                SequencerTab.namesHistory(word),
          },
        equipment => {
            'tab': (word) => EquipmentTab.fromQuery(word) != null,
          },
        settings => {
            'section': (word) => SettingsSectionId.resolve(word) != null,
          },
        darkroom => {
            'tab': (word) => DarkroomTab.parse(word) != null,
            'view': (word) =>
                DarkroomTargetView.values.any((view) => view.name == word),
          },
        // Its `?tab=` is a Science view (see [redirect]).
        science => {'tab': (word) => ScienceTab.fromQuery(word) != null},
        _ => const {},
      };

  /// The screen [uri] shows, or null for a page that is none of [AppScreen].
  static AppScreen? screenAt(Uri uri) {
    final route = of(uri.toString());
    if (route != planner) return route?.screen;
    return switch (PlannerTab.fromQuery(uri.queryParameters['tab'])) {
      PlannerTab.targets => AppScreen.planTargets,
      PlannerTab.framing => AppScreen.framing,
      PlannerTab.planetarium => AppScreen.planetarium,
      PlannerTab.recommendation ||
      PlannerTab.discover ||
      null =>
        AppScreen.planner,
    };
  }

  /// The route [location] shows, or null when no route matches it.
  ///
  /// A path below a route that declares no such child (`/planner/queue`)
  /// resolves to that route.
  static AppRoute? of(String location) {
    final segments = _segments(location);
    AppRoute? best;
    var bestLength = -1;
    for (final route in values) {
      final pattern = _segments(route.path);
      if (pattern.length > segments.length) continue;
      if (pattern.length <= bestLength) continue;
      var matches = true;
      for (var i = 0; i < pattern.length; i++) {
        if (!pattern[i].startsWith(':') && pattern[i] != segments[i]) {
          matches = false;
          break;
        }
      }
      if (matches) {
        best = route;
        bestLength = pattern.length;
      }
    }
    return best;
  }

  /// Whether [location] is this route or a route nested below it.
  bool contains(String location) {
    for (var route = of(location); route != null; route = route.parent) {
      if (route == this) return true;
    }
    return false;
  }

  static List<String> _segments(String location) {
    final path = Uri.tryParse(location)?.path ?? location.split('?').first;
    return [
      for (final segment in path.split('/'))
        if (segment.isNotEmpty) segment,
    ];
  }

  static String _withQuery(
    String location,
    Map<String, String> extra, {
    required String drop,
  }) {
    final uri = Uri.parse(location);
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      for (final entry in extra.entries)
        if (entry.key != drop) entry.key: entry.value,
    }).toString();
  }
}

/// A sky position handed to the planetarium or framing view as
/// `?ra=&dec=&name=`. RA is decimal hours, Dec decimal degrees.
@immutable
class SkyTarget {
  const SkyTarget({
    required this.raHours,
    required this.decDegrees,
    this.name,
  });

  final double raHours;
  final double decDegrees;
  final String? name;

  /// The target a query names, or null when it is absent or invalid.
  ///
  /// Out-of-range values are rejected rather than clamped: a link that says
  /// "Dec 130°" is a broken link, and silently showing some other patch of
  /// sky would be worse than ignoring it.
  static SkyTarget? fromQuery(Map<String, String> query) {
    final ra = double.tryParse(query['ra'] ?? '');
    final dec = double.tryParse(query['dec'] ?? '');
    if (ra == null || dec == null) return null;
    final name = query['name']?.trim();
    final target = SkyTarget(
      raHours: ra,
      decDegrees: dec,
      name: name == null || name.isEmpty ? null : name,
    );
    return target.isOnTheSky ? target : null;
  }

  /// Whether the position is a real RA/Dec.
  bool get isOnTheSky =>
      raHours >= 0 && raHours < 24 && decDegrees >= -90 && decDegrees <= 90;

  Map<String, String> get query => {
        'ra': raHours.toStringAsFixed(6),
        'dec': decDegrees.toStringAsFixed(6),
        if (name != null && name!.trim().isNotEmpty) 'name': name!.trim(),
      };
}

/// Locations for routes that take parameters. A route without any is
/// [AppRoute.path].
abstract final class AppRoutes {
  /// The location of a place a core model names.
  static String locationOf(Destination destination) => switch (destination) {
        ScreenDestination(:final screen) => _screenLocation(screen),
        SettingsDestination(:final topic) => settings(switch (topic) {
            SettingsTopic.location => SettingsSectionId.location,
            SettingsTopic.filesStorage => SettingsSectionId.filesStorage,
            SettingsTopic.plateSolving => SettingsSectionId.plateSolving,
            SettingsTopic.endOfNightCalibration =>
              SettingsSectionId.endOfNightCalibration,
            SettingsTopic.weatherSafety => SettingsSectionId.weatherSafety,
            SettingsTopic.sequencer => SettingsSectionId.sequencer,
          }),
        FirstLightDestination() => imaging(firstLight: true),
        DarkroomDestination(:final target?, :final framingCheck) =>
          darkroom(DarkroomRoute(
            target: target,
            view: framingCheck
                ? DarkroomTargetView.framing
                : DarkroomTargetView.detail,
          )),
        DarkroomDestination() =>
          darkroom(const DarkroomRoute(tab: DarkroomTab.activity)),
      };

  static String _screenLocation(AppScreen screen) => switch (screen) {
        AppScreen.dashboard => AppRoute.tonight.path,
        AppScreen.equipment => AppRoute.equipment.path,
        AppScreen.imaging => AppRoute.imaging.path,
        AppScreen.guiding => AppRoute.guiding.path,
        AppScreen.sequencer => AppRoute.sequencer.path,
        AppScreen.planner => AppRoute.planner.path,
        AppScreen.planTargets => planner(tab: PlannerTab.targets),
        AppScreen.planetarium => planner(tab: PlannerTab.planetarium),
        AppScreen.framing => planner(tab: PlannerTab.framing),
        AppScreen.analytics => AppRoute.analytics.path,
        AppScreen.darkroom => AppRoute.darkroom.path,
        AppScreen.flatWizard => AppRoute.flatWizard.path,
        AppScreen.weather => AppRoute.weather.path,
        AppScreen.diagnostics => AppRoute.diagnosticsDump.path,
        AppScreen.settings => AppRoute.settings.path,
        AppScreen.plateSolving => AppRoute.plateSolvingSettings.path,
      };

  static String planner({
    PlannerTab? tab,
    DiscoverView? view,
    SkyTarget? target,
  }) =>
      _location(AppRoute.planner.path, {
        if (tab != null) 'tab': tab.word,
        if (view != null) 'view': view.word,
        ...?target?.query,
      });

  /// Plan > Targets, on the group named by [group] (a group id, or
  /// [plannerMosaicsGroupWord]) with the target [target] selected.
  static String planTargets({String? group, int? target}) =>
      _location(AppRoute.planner.path, {
        'tab': PlannerTab.targets.word,
        if (group != null) 'group': group,
        if (target != null) 'target': '$target',
      });

  /// The planetarium centered on [target].
  static String skyAt(SkyTarget target) =>
      planner(tab: PlannerTab.planetarium, target: target);

  /// Framing with [target] loaded.
  static String framingAt(SkyTarget target) =>
      planner(tab: PlannerTab.framing, target: target);

  static String analytics({AnalyticsTab? tab, ScienceTab? scienceView}) =>
      _location(AppRoute.analytics.path, {
        if (tab != null) 'tab': tab.word,
        if (scienceView != null) 'view': scienceView.word,
      });

  /// Analytics > Session on [view].
  static String session({SessionView? view}) =>
      _location(AppRoute.analytics.path, {
        'tab': AnalyticsTab.session.word,
        if (view != null) 'view': view.word,
      });

  /// The optical diagnostics of the session Analytics > Session is showing.
  static String sessionOptics() => session(view: SessionView.optics);

  /// Analytics > History, optionally narrowed to one saved sequence's runs.
  static String history({int? sequenceId}) =>
      _location(AppRoute.analytics.path, {
        'tab': AnalyticsTab.history.word,
        if (sequenceId != null) 'sequence': '$sequenceId',
      });

  /// One night of Analytics > History, opened on [view]. [sequenceId] keeps
  /// the list's sequence filter for the way back.
  static String night(NightRef night, {NightView? view, int? sequenceId}) =>
      _location(AppRoute.analytics.path, {
        'tab': AnalyticsTab.history.word,
        ...night.query,
        if (view != null) 'view': view.word,
        if (sequenceId != null) 'sequence': '$sequenceId',
      });

  /// Analytics > Science > Observing alerts.
  static String observingAlerts() =>
      analytics(tab: AnalyticsTab.science, scienceView: ScienceTab.transients);

  /// Equipment on [tab], or on whatever tab it last showed when null.
  static String equipment({EquipmentTab? tab}) =>
      _location(AppRoute.equipment.path, {if (tab != null) 'tab': tab.word});

  static String sequencer({SequencerTab? tab}) =>
      _location(AppRoute.sequencer.path, {if (tab != null) 'tab': tab.word});

  /// Settings on [section], or on whatever it last showed when null.
  static String settings([SettingsSectionId? section]) =>
      _location(AppRoute.settings.path, {
        if (section != null) 'section': section.key,
      });

  /// Settings on [section], with the row or heading titled [row] scrolled
  /// into view and marked for a moment.
  static String settingsRow(SettingsSectionId section, String row) =>
      _location(AppRoute.settings.path, {
        'section': section.key,
        settingsRowParam: row,
      });

  /// The query parameter that names the row [settingsRow] points at.
  static const String settingsRowParam = 'row';

  static String darkroom(DarkroomRoute route) =>
      _location(AppRoute.darkroom.path, route.query);

  /// Imaging; [firstLight] opens the first-light flow once on arrival.
  static String imaging({bool firstLight = false}) =>
      _location(AppRoute.imaging.path, {
        if (firstLight) _firstLight: '1',
      });

  /// Whether [uri] is an [imaging] location that asks for the first-light
  /// flow.
  static bool asksForFirstLight(Uri uri) =>
      uri.queryParameters[_firstLight] == '1';

  static const String _firstLight = 'firstLight';

  static String imagingPreview(String imageId) =>
      _withParam(AppRoute.imagingPreview, Uri.encodeComponent(imageId));

  /// The report of the night [sessionId] names; lands on its History page.
  static String sessionReviewOfSession(int sessionId) =>
      _location(AppRoute.sessionReview.path, {'session': '$sessionId'});

  static String stackResult(int resultId) =>
      _location(AppRoute.stackResult.path, {'id': '$resultId'});

  static String mosaicProject(int projectId) =>
      _withParam(AppRoute.mosaicProject, '$projectId');

  static String _location(String path, Map<String, String> query) =>
      query.isEmpty ? path : Uri(path: path, queryParameters: query).toString();

  static String _withParam(AppRoute route, String value) =>
      route.path.replaceFirst(RegExp(r':\w+'), value);
}

extension SettingsNavigation on GoRouter {
  /// Shows Settings on [section]. Works whether or not Settings is already
  /// open: the Settings screen follows every navigation to its route, so a
  /// link names its destination and nothing else.
  void goToSettings([SettingsSectionId? section]) =>
      go(AppRoutes.settings(section));
}

/// The one way to open Settings from a widget.
void openSettings(BuildContext context, [SettingsSectionId? section]) =>
    GoRouter.of(context).goToSettings(section);

/// Opens Settings on [section] at the row or heading titled [row].
void openSettingsRow(
  BuildContext context,
  SettingsSectionId section,
  String row,
) =>
    GoRouter.of(context).go(AppRoutes.settingsRow(section, row));
