import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/darkroom/targets/darkroom_targets_model.dart';
import 'package:skotiq_app/screens/planner/targets/plan_targets_tab.dart';
import 'package:skotiq_app/services/run_dashboard_providers.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show AstronomyCalculations;
import 'package:skotiq_core/backend.dart' show HostNotLinkedException;
import 'package:skotiq_core/database.dart' as ndb;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart'
    show planningNight, schedulerRejectionChipLabel;
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import '../../../harness/provider_teardown.dart';
import '../scheduler_test_doubles.dart';
import 'plan_targets_test_support.dart';

ndb.DbTarget _target(int id, String name) => ndb.DbTarget(
      id: id,
      name: name,
      objectType: 'Galaxy',
      ra: 2.37,
      dec: 42.3,
      minAltitude: 30.0,
      priority: 5,
      totalPlannedSubs: 0,
      capturedSubs: 0,
      totalIntegrationSecs: 0.0,
      goalIntegrationSecs: 0.0,
      createdAt: DateTime(2026, 11, 3),
      updatedAt: DateTime(2026, 11, 3),
      isFavorite: false,
    );

ndb.DbCapturedImage _frame(
  int id,
  int targetId, {
  String type = 'light',
  bool accepted = true,
  double seconds = 180,
}) =>
    ndb.DbCapturedImage(
      id: id,
      filePath: '/captures/$id.fits',
      fileName: '$id.fits',
      fileFormat: 'fits',
      sessionId: 1,
      targetId: targetId,
      frameType: type,
      exposureDuration: seconds,
      binX: 1,
      binY: 1,
      filter: 'L',
      isPlateSolved: false,
      capturedAt: DateTime(2026, 11, 3, 21).add(Duration(minutes: 4 * id)),
      createdAt: DateTime(2026, 11, 3, 21),
      isAccepted: accepted,
    );

final _ngc = _target(1, 'NGC0891');
final _m74 = _target(2, 'M74');

/// 638 accepted 180 s lights of NGC0891 (31.9 h), two rejected, one dark, and
/// one 60 s light of M74.
final _frames = [
  for (var i = 0; i < 638; i++) _frame(i + 1, 1),
  _frame(700, 1, accepted: false),
  _frame(701, 1, accepted: false),
  _frame(702, 1, type: 'dark'),
  _frame(800, 2, seconds: 60),
];

final _fall = Project(
  id: 7,
  name: 'Fall galaxies',
  createdAt: DateTime.utc(2026, 11, 1),
  updatedAt: DateTime.utc(2026, 11, 1),
);

List<Override> _overrides({
  List<ndb.DbTarget>? targets,
  List<Project> groups = const [],
  LocationSettings? site,
  List<Override> extra = const [],
}) =>
    [
      inMemoryDatabaseOverride(),
      allDbTargetsProvider.overrideWith(
        (ref) => Stream.value(targets ?? [_ngc, _m74]),
      ),
      allDbImagesProvider.overrideWith(
        (ref) => Stream.value(targets == null ? _frames : const []),
      ),
      projectListProvider.overrideWith((ref) => Stream.value(groups)),
      groupMembersProvider.overrideWith(
        (ref) async => {
          for (final g in groups) g.id!: {2},
        },
      ),
      ...planTargetsTabOverrides(site: site),
      ...extra,
    ];

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  List<ndb.DbTarget>? targets,
  List<Project> groups = const [],
  Size size = const Size(1400, 900),
  String? initialGroup,
  LocationSettings? site,
  List<Override> extra = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(
        targets: targets,
        groups: groups,
        site: site,
        extra: extra,
      ),
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(body: PlanTargetsTab(initialGroup: initialGroup)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(PlanTargetsTab)),
  );
}

void _expectNoLayoutError(WidgetTester tester) {
  final error = tester.takeException();
  expect(
    error,
    isNull,
    reason: error is FlutterError ? error.toStringDeep() : '$error',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'a target with no goal shows the hours the Darkroom shows, not 0s / 0s',
      (tester) async {
    final container = await _pump(tester);

    final row = container
        .read(planTargetsProvider)
        .requireValue
        .singleWhere((t) => t.name == 'NGC0891');
    final darkroom = buildDarkroomTargets(
      framesByTarget: {
        'NGC0891': [
          for (final f in _frames)
            if (f.targetId == 1 && f.frameType == 'light') f,
        ],
      },
      masters: const [],
      targetRows: [_ngc],
      foldedByMaster: const {},
    ).single;

    expect(row.integratedSecs, darkroom.keptSeconds);
    expect(row.integratedSecs, 638 * 180);
    // Nights, as the Darkroom counts them, not sessions.
    expect(darkroom.nights.length, greaterThan(1));
    expect(row.progress.nightCount, darkroom.nights.length);
    // The detail open beside the list labels its count as nights.
    expect(find.textContaining(RegExp(r'^NIGHTS?$')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^SESSIONS?$')), findsNothing);
    // Listed and, as the first row, opened beside the list.
    expect(find.text('31.9h · no goal'), findsOneWidget);
    expect(find.textContaining('0s / 0s'), findsNothing);
    await settleProviderTeardown(tester);
  });

  // A run started with Image tonight imaged M31 while Plan > Targets
  // listed M31 as "Ready" (only the autopilot's own target read as imaging).
  for (final live in [true, false]) {
    testWidgets(
        'a run started outside the autopilot marks its target imaging: $live',
        (tester) async {
      await _pump(
        tester,
        extra: [
          runRecordProvider.overrideWith(
            (ref) => RunRecordNotifier(
              ref,
              RunRecord(
                lifecycle: live
                    ? SequenceExecutionState.running
                    : SequenceExecutionState.completed,
              ),
            ),
          ),
          runDashboardActiveTargetProvider.overrideWithValue(
            TargetHeaderNode(targetName: 'm74', raHours: 1.6, decDegrees: 15.8),
          ),
        ],
      );
      final row = find.byKey(const ValueKey('plan-target-row-2'));
      expect(
        find.descendant(of: row, matching: find.text('Imaging now')),
        live ? findsOneWidget : findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-target-row-1')),
          matching: find.text('Imaging now'),
        ),
        findsNothing,
      );
      await settleProviderTeardown(tester);
    });
  }

  // A target the autopilot rules out reads the scheduler's own reason,
  // shortened by the one ladder in skotiq_core.
  for (final (reason, chip) in const [
    ('required filter Ha not in wheel', 'Filter missing'),
    ('outside time window 22:00–02:00', 'Outside window'),
  ]) {
    testWidgets('a ruled-out target reads "$chip"', (tester) async {
      await _pump(
        tester,
        extra: [
          currentSchedulerDecisionProvider.overrideWith(
            (ref) => FakeCurrentSchedulerDecisionNotifier(
              SchedulerDecision(
                score: 0,
                reasoning: const [],
                evaluatedAt: DateTime.utc(2026, 11, 3, 22),
                scoredCandidates: [
                  TargetScore(
                    targetId: 2,
                    targetName: 'M74',
                    totalScore: 0,
                    factors: const [],
                    hardConstraintFailed: true,
                    rejections: [SchedulerRejection.fromSentence(reason)],
                  ),
                ],
              ),
            ),
          ),
        ],
      );
      expect(
        schedulerRejectionChipLabel(SchedulerRejection.fromSentence(reason)),
        chip,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-target-row-2')),
          matching: find.text(chip),
        ),
        findsOneWidget,
      );
      await settleProviderTeardown(tester);
    });
  }

  testWidgets(
      'on a phone with no imaging host the autopilot line says the pick '
      'is the host\'s, and the targets stay listed', (tester) async {
    await _pump(
      tester,
      extra: [
        launchRoleProvider.overrideWithValue(LaunchRole.mobile),
        schedulerPreviewDecisionProvider.overrideWith(
          (ref) => Future<SchedulerDecision>.error(
            UnsupportedError('requires the native bridge'),
          ),
        ),
      ],
    );
    expect(
      find.text(
        'Could not score the next target: ${const HostNotLinkedException()}',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('plan-target-row-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan-target-row-2')), findsOneWidget);
    await settleProviderTeardown(tester);
  });

  testWidgets('a host whose preview fails says why, in its own words',
      (tester) async {
    await _pump(
      tester,
      extra: [
        schedulerPreviewDecisionProvider.overrideWith(
          (ref) => Future<SchedulerDecision>.error(
            StateError('the target list could not be read'),
          ),
        ),
      ],
    );
    expect(
      find.text(
        'Could not score the next target: the target list could not be read',
      ),
      findsOneWidget,
    );
    await settleProviderTeardown(tester);
  });

  testWidgets('choosing a group narrows the list and the autopilot to it',
      (tester) async {
    final container = await _pump(tester, groups: [_fall]);
    expect(find.byKey(const ValueKey('plan-target-row-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan-target-row-2')), findsOneWidget);
    expect(container.read(activeProjectIdProvider), isNull);

    await tester.tap(find.byKey(const ValueKey('plan-targets-group-chip')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fall galaxies').last);
    await tester.pumpAndSettle();

    // The autopilot's candidates are scoped by the active group.
    expect(container.read(activeProjectIdProvider), 7);
    expect(find.byKey(const ValueKey('plan-target-row-1')), findsNothing);
    expect(find.byKey(const ValueKey('plan-target-row-2')), findsOneWidget);
    expect(find.text('Autopilot · Fall galaxies'), findsOneWidget);
    await settleProviderTeardown(tester);
  });

  testWidgets('with no targets the tab shows one way forward and no filters',
      (tester) async {
    await _pump(tester, targets: const []);

    expect(find.text('No targets yet'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('plan-targets-add-first')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan-targets-search')), findsNothing);
    expect(find.byKey(const ValueKey('plan-targets-sort-chip')), findsNothing);
    await settleProviderTeardown(tester);
  });

  testWidgets('a link to the mosaics group opens the mosaics', (tester) async {
    await _pump(tester, initialGroup: 'mosaics');

    expect(find.text('No mosaics yet'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('plan-targets-new-mosaic')), findsOneWidget);
    expect(find.byKey(const ValueKey('plan-target-row-1')), findsNothing);
    await settleProviderTeardown(tester);
  });

  // NGC 891 from latitude 47 is above the true horizon for all but a short
  // while each day and peaks at 85 degrees.
  for (final (name, floor, text) in [
    (
      'the minimum altitude',
      const AltitudeFloor(horizon: null, minimumDeg: 0),
      'Clears 0° from ',
    ),
    (
      'the horizon',
      AltitudeFloor(
        horizon: SiteHorizonProfile.fromJson(
          '{"N":88,"NE":89,"E":89,"SE":89,"S":89,"SW":89,"W":89,"NW":89}',
        ),
        minimumDeg: 0,
      ),
      'Does not clear your horizon in darkness tonight',
    ),
  ]) {
    testWidgets("a target's tonight line names the floor in force: $name",
        (tester) async {
      await _pump(
        tester,
        site: const LocationSettings(latitude: 47, longitude: -71),
        extra: [altitudeFloorProvider.overrideWithValue(floor)],
      );
      await tester.tap(find.text('NGC0891'));
      await tester.pumpAndSettle();

      final line = tester.widget<Text>(
        find.byKey(const Key('target-detail-tonight-window')),
      );
      expect(line.data, startsWith(text));
      await settleProviderTeardown(tester);
    });
  }

  // The tonight window is the floor's own search over astronomical dark, so
  // it agrees with Best tonight to the minute instead of a ten-minute grid.
  testWidgets('the tonight window is the floor search over the dark',
      (tester) async {
    final now = DateTime(2026, 11, 3, 15);
    const floor = AltitudeFloor(horizon: null, minimumDeg: 30);
    await _pump(
      tester,
      site: const LocationSettings(latitude: 47, longitude: -71),
      extra: [
        altitudeFloorProvider.overrideWithValue(floor),
        clockProvider.overrideWithValue(_StoppedClock(now)),
      ],
    );
    await tester.tap(find.text('NGC0891'));
    await tester.pumpAndSettle();

    final night = AstronomyCalculations.nightAt(
      now: now,
      latitudeDeg: 47,
      longitudeDeg: -71,
    );
    final window = floor.windowAbove(
      raDeg: _ngc.ra * 15,
      decDeg: _ngc.dec,
      from: night.astronomicalDusk!,
      until: night.astronomicalDawn!,
      latitudeDeg: 47,
      longitudeDeg: -71,
    )!;
    final line = tester.widget<Text>(
      find.byKey(const Key('target-detail-tonight-window')),
    );
    expect(
      line.data,
      contains(
        'from ${ClockFormat.hm(window.start.toLocal())} to '
        '${ClockFormat.hm(window.end.toLocal())},',
      ),
    );
    await settleProviderTeardown(tester);
  });

  // At 55° N in June there is no astronomical dark; the window is the one the
  // sequence builder plans in (planningNight), here nautical dark.
  testWidgets('a summer night with no astronomical dark still has a window',
      (tester) async {
    final now = DateTime.utc(2024, 6, 21, 22);
    const site = LocationSettings(latitude: 55, longitude: -2);
    const floor = AltitudeFloor(horizon: null, minimumDeg: 30);
    final vega = _target(3, 'Vega').copyWith(ra: 18.6, dec: 38.8);
    await _pump(
      tester,
      targets: [vega],
      site: site,
      extra: [
        altitudeFloorProvider.overrideWithValue(floor),
        clockProvider.overrideWithValue(_StoppedClock(now)),
      ],
    );
    final night = planningNight(
      now: now,
      latitudeDeg: site.latitude,
      longitudeDeg: site.longitude,
    )!;
    expect(night.twilight.astronomicalDusk, isNull);
    final window = floor.windowAbove(
      raDeg: vega.ra * 15,
      decDeg: vega.dec,
      from: night.start,
      until: night.end,
      latitudeDeg: site.latitude,
      longitudeDeg: site.longitude,
    )!;
    final line = tester.widget<Text>(
      find.byKey(const Key('target-detail-tonight-window')),
    );
    expect(
      line.data,
      contains(
        'from ${ClockFormat.hm(window.start.toLocal())} to '
        '${ClockFormat.hm(window.end.toLocal())},',
      ),
    );
    await settleProviderTeardown(tester);
  });

  group('a site seven hours off the device zone', () {
    const site = LocationSettings(latitude: 47, longitude: -71);
    Duration offsetAt(DateTime at) =>
        at.timeZoneOffset + const Duration(hours: 7);

    // Half an hour before the night's dawn the night is still on. Read as an
    // instant, the site clock's rendering lands after that dawn.
    testWidgets('tonight is the night in progress', (tester) async {
      final night = AstronomyCalculations.nightAt(
        now: DateTime(2026, 11, 3, 22),
        latitudeDeg: 47,
        longitudeDeg: -71,
      );
      final at = night.astronomicalDawn!.subtract(const Duration(minutes: 30));
      await _pump(
        tester,
        site: site,
        extra: [
          altitudeFloorProvider.overrideWithValue(
            const AltitudeFloor(horizon: null, minimumDeg: 0),
          ),
          clockProvider.overrideWithValue(_StoppedSiteClock(at, offsetAt(at))),
        ],
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-target-row-1')),
          matching: find.text('Up now'),
        ),
        findsOneWidget,
      );
      await settleProviderTeardown(tester);
    });

    testWidgets('rise times and the tonight line read on the site clock',
        (tester) async {
      final at = DateTime(2026, 11, 3, 15);
      const floor = AltitudeFloor(horizon: null, minimumDeg: 30);
      final clock = _StoppedSiteClock(at, offsetAt(at));
      String hm(DateTime t) => clock.hm(t);
      await _pump(
        tester,
        site: site,
        extra: [
          altitudeFloorProvider.overrideWithValue(floor),
          clockProvider.overrideWithValue(clock),
        ],
      );
      final night = AstronomyCalculations.nightAt(
        now: at,
        latitudeDeg: 47,
        longitudeDeg: -71,
      );
      final window = floor.windowAbove(
        raDeg: _ngc.ra * 15,
        decDeg: _ngc.dec,
        from: night.astronomicalDusk!,
        until: night.astronomicalDawn!,
        latitudeDeg: 47,
        longitudeDeg: -71,
      )!;

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('plan-target-row-1')),
          matching: find.text('Up ${hm(window.start)}'),
        ),
        findsOneWidget,
      );
      final next = tester.widget<Text>(
        find.textContaining('Nothing can be imaged until'),
      );
      expect(next.data, contains(hm(window.start)));

      await tester.tap(find.text('NGC0891'));
      await tester.pumpAndSettle();
      final line = tester.widget<Text>(
        find.byKey(const Key('target-detail-tonight-window')),
      );
      expect(
        line.data,
        contains('from ${hm(window.start)} to ${hm(window.end)},'),
      );
      expect(find.text('now ${hm(at)}'), findsOneWidget);
      await settleProviderTeardown(tester);
    });
  });

  // New York leaves daylight time at 02:00 on 2026-11-01. A band drawn from
  // site-clock renderings, which carry this device's zone, put "now" an hour
  // off its time on that night; this test only bites on a device in such a
  // zone.
  testWidgets('the night band puts now at its instant on a DST-change night',
      (tester) async {
    const site = LocationSettings(latitude: 47, longitude: -71);
    final at = DateTime.utc(2026, 11, 1, 9);
    final clock = _StoppedSiteClock(at, const Duration(hours: 2));
    await _pump(
      tester,
      site: site,
      extra: [
        altitudeFloorProvider.overrideWithValue(
          const AltitudeFloor(horizon: null, minimumDeg: 0),
        ),
        clockProvider.overrideWithValue(clock),
      ],
    );
    await tester.tap(find.text('NGC0891'));
    await tester.pumpAndSettle();

    final night = AstronomyCalculations.nightAt(
      now: at,
      latitudeDeg: 47,
      longitudeDeg: -71,
    );
    final sunset = night.sunset!;
    final sunrise = night.sunrise!;
    final expected = at.difference(sunset).inMilliseconds /
        sunrise.difference(sunset).inMilliseconds;
    final band = tester.widget<NightBand>(find.byType(NightBand));
    expect(band.fractionOf(band.now), closeTo(expected, 1e-6));
    expect(
        band.fractionOf(band.astroDark),
        closeTo(
            night.astronomicalDusk!.difference(sunset).inMilliseconds /
                sunrise.difference(sunset).inMilliseconds,
            1e-6));
    expect(find.text('now ${ClockFormat.hm(clock.wallClockOf(at))}'),
        findsOneWidget);
    await settleProviderTeardown(tester);
  });

  testWidgets('at phone width every row keeps its name and nothing overflows',
      (tester) async {
    await _pump(tester, size: const Size(390, 844));

    expect(find.text('NGC0891'), findsOneWidget);
    expect(find.text('M74'), findsOneWidget);
    expect(find.text('31.9h · no goal'), findsOneWidget);
    _expectNoLayoutError(tester);
    // A row opens the target over the list.
    await tester.tap(find.text('NGC0891'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('plan-target-back')), findsOneWidget);
    expect(find.text('Goals'), findsOneWidget);
    _expectNoLayoutError(tester);
    await settleProviderTeardown(tester);
  });
}

class _StoppedClock implements Clock {
  const _StoppedClock(this.at);

  final DateTime at;

  @override
  DateTime now() => at;

  @override
  DateTime nowUtc() => at.toUtc();

  @override
  Duration get utcOffset => at.timeZoneOffset;

  @override
  DateTime fromUtc(DateTime utc) => utc.toLocal();
}

/// A site clock stopped at [at], [utcOffset] ahead of UTC.
class _StoppedSiteClock implements Clock {
  _StoppedSiteClock(this.at, this.utcOffset)
      : _site = FixedOffsetClock(utcOffset: utcOffset, label: 'Site');

  final DateTime at;
  final FixedOffsetClock _site;

  @override
  final Duration utcOffset;

  @override
  DateTime now() => _site.wallClockOf(at);

  @override
  DateTime nowUtc() => at.toUtc();

  @override
  DateTime fromUtc(DateTime utc) => _site.fromUtc(utc);
}
