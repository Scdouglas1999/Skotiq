// Overview shows readiness before a run and the current operation during it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/panel/overview/after_run_section.dart';
import 'package:skotiq_app/screens/night_control/panel/overview/overview_sections.dart';
import 'package:skotiq_app/screens/night_control/panel/overview/overview_tab.dart';
import 'package:skotiq_core/models.dart'
    show AppScreen, NextUseActionId, ScreenDestination, stepFor;
import 'package:skotiq_core/providers.dart' show tutorialProgressDaoProvider;

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;

import '../fixtures/night_fixtures.dart';
import 'panel_test_support.dart';

/// The log's lines, for the scroll tests to add to.
final _logLines = StateProvider<List<NightLogEntryVm>>((ref) => const []);

List<NightLogEntryVm> _lines(int from, int count) => <NightLogEntryVm>[
      // Newest first: line [from + count - 1] down to line [from].
      for (var i = from + count - 1; i >= from; i--)
        NightLogEntryVm(
          at: DateTime(2026, 10, 20, 22).add(Duration(minutes: i)),
          message: NightText.literal('line $i'),
        ),
    ];

Future<ProviderContainer> _pumpLog(WidgetTester tester) async {
  final container = ProviderContainer(overrides: [
    _logLines.overrideWith((ref) => _lines(0, 40)),
  ]);
  addTearDown(container.dispose);
  await pumpPanel(
    tester,
    container: container,
    overrides: const [],
    child: Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        height: 220,
        child: Consumer(
          builder: (context, ref, _) =>
              NightLogSection(entries: ref.watch(_logLines)),
        ),
      ),
    ),
  );
  return container;
}

void main() {
  group('log', () {
    testWidgets('at the top, a new line shows above the last', (tester) async {
      final container = await _pumpLog(tester);
      expect(find.text('line 39'), findsOneWidget);
      container.read(_logLines.notifier).state = [
        ..._lines(40, 2),
        ...container.read(_logLines),
      ];
      await tester.pump();
      expect(find.text('line 41'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('line 41')).dy,
        lessThan(tester.getTopLeft(find.text('line 40')).dy),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('scrolled away to read, the lines being read hold still',
        (tester) async {
      final container = await _pumpLog(tester);
      await tester.drag(find.byType(ListView), const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(find.text('line 39'), findsNothing);
      final reading = find.text('line 25');
      expect(reading, findsOneWidget);
      final before = tester.getTopLeft(reading);

      container.read(_logLines.notifier).state = [
        ..._lines(40, 3),
        ...container.read(_logLines),
      ];
      await tester.pump();
      expect(tester.getTopLeft(reading), before);
      expect(find.text('line 42'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets(
      'a running night shows the operation, frame, session, sky and log',
      (tester) async {
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: NightFixtures.running()),
    );

    expect(find.text('Last frame · #43'), findsOneWidget);
    expect(find.text('vs night median'), findsOneWidget);
    expect(find.text('2.13'), findsOneWidget);
    expect(find.text('Session'), findsOneWidget);
    expect(find.textContaining('87 frames'), findsOneWidget);
    expect(find.text('Equipment'), findsOneWidget);
    expect(find.text('−10.0 °C · 20% · g139 o21 · 1×1'), findsOneWidget);
    expect(find.text('Capturing'), findsWidgets);
    expect(find.text('139'), findsOneWidget);
    expect(find.text('Safe'), findsOneWidget);
    expect(find.text('Before you start'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('#43 Ha accepted · HFR 2.13'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('23:49'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // A stopped run read "Not set up"; now that it reads Stopped, it also
  // says what is left to do.
  testWidgets('a finished night offers the session and what the run left on',
      (tester) async {
    final container = ProviderContainer(
      overrides: panelOverrides(board: NightFixtures.finished()),
    );
    addTearDown(container.dispose);
    await pumpPanel(
      tester,
      container: container,
      overrides: const [],
      child: const NightOverviewTab(),
    );

    expect(find.text('After the run'), findsOneWidget);
    expect(find.text('Review session'), findsOneWidget);
    expect(find.text('Before you start'), findsNothing);

    await tester.tap(find.text('Park mount…'));
    await tester.pump();
    expect(container.read(nightPanelTabProvider), NightPanelTab.mount);

    container.read(nightPanelTabProvider.notifier).state =
        NightPanelTab.overview;
    await tester.tap(find.text('Warm camera…'));
    await tester.pump();
    expect(container.read(nightPanelTabProvider), NightPanelTab.camera);
  });

  // After a run, what would keep the next one from
  // starting stays on Overview with its fix; warnings do not.
  testWidgets('a finished night keeps what blocks the next run',
      (tester) async {
    final f = NightFixtures.finished();
    final board = NightBoard(
      phase: f.phase,
      header: f.header,
      timeline: f.timeline,
      target: f.target,
      plan: f.plan,
      steps: f.steps,
      upcoming: f.upcoming,
      frames: f.frames,
      frameSeries: f.frameSeries,
      guideSeries: f.guideSeries,
      temperatureSeries: f.temperatureSeries,
      lastFrame: f.lastFrame,
      session: f.session,
      equipment: f.equipment,
      conditions: f.conditions,
      log: f.log,
      checklist: const <ChecklistItemVm>[
        ChecklistItemVm(
          id: ChecklistItemId.camera,
          state: ChecklistItemState.blocked,
          title: NightText.literal('Camera'),
          detail: NightText.literal('Not connected'),
          actionLabel: NightText.literal('Connect'),
          destination: ScreenDestination(AppScreen.equipment),
        ),
        ChecklistItemVm(
          id: ChecklistItemId.weather,
          state: ChecklistItemState.attention,
          title: NightText.literal('Weather'),
          detail: NightText.literal('No source'),
        ),
      ],
      actions: f.actions,
      actionState: f.actionState,
    );
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: board),
    );
    expect(find.text('After the run'), findsOneWidget);
    expect(find.text('Before you start'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('No source'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a running night has no After the run block', (tester) async {
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: NightFixtures.running()),
    );
    expect(find.text('After the run'), findsNothing);
  });

  testWidgets('nothing left on: the session and the flats are offered',
      (tester) async {
    var reviews = 0;
    var flats = 0;
    await pumpPanel(
      tester,
      overrides: const [],
      child: NightAfterRunView(
        onReview: () => reviews++,
        onFlats: () => flats++,
        onPark: null,
        onWarm: null,
      ),
    );
    expect(find.text('Park mount…'), findsNothing);
    expect(find.text('Warm camera…'), findsNothing);
    await tester.tap(find.text('Review session'));
    expect(reviews, 1);
    await tester.tap(find.text('Take flats…'));
    expect(flats, 1);
  });

  testWidgets('before a run the checklist replaces frame and session',
      (tester) async {
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: NightFixtures.ready()),
    );

    expect(find.text('Before you start'), findsOneWidget);
    expect(find.text('Equipment'), findsOneWidget);
    expect(find.text('2 to look at'), findsOneWidget);
    expect(find.text('Last frame'), findsNothing);
    expect(find.text('Session'), findsNothing);
    // The state mark is a glyph; its meaning is read out.
    expect(
      find.bySemanticsLabel('Guider, needs a look, connected · not looping'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('no weather source says so in the Conditions header',
      (tester) async {
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: NightFixtures.ready()),
    );

    expect(find.text('no weather source'), findsOneWidget);
    expect(find.text('Safe'), findsNothing);
    // Only what the app knows without a source is listed.
    expect(find.text('set 23:09'), findsOneWidget);
    expect(find.text('Clouds'), findsNothing);
  });

  testWidgets('an internet-only source is labeled as one', (tester) async {
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(
        board: NightFixtures.running(),
        conditions: const NightConditionsVm(
          source: ConditionsSource.internet,
          metrics: <MetricVm>[
            MetricVm(
              label: NightText('nightSessionCloudsNow'),
              value: '20%',
            ),
          ],
        ),
      ),
    );

    expect(find.text('internet only'), findsOneWidget);
    expect(find.text('Clouds now'), findsOneWidget);
    expect(find.text('Safe'), findsNothing);
  });

  group('next step', () {
    testWidgets('before a run it follows the checklist', (tester) async {
      await pumpPanel(
        tester,
        child: const NightOverviewTab(),
        overrides: panelOverrides(
          board: NightFixtures.ready(),
          nextStep: stepFor(NextUseActionId.configurePlateSolver),
        ),
      );
      expect(find.text('Next step'), findsOneWidget);
      expect(find.text('Confirm your plate solver'), findsOneWidget);
      expect(find.text('Review solving'), findsOneWidget);
      expect(find.text('Not now'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('with no step left it is not shown', (tester) async {
      await pumpPanel(
        tester,
        child: const NightOverviewTab(),
        overrides: panelOverrides(board: NightFixtures.ready()),
      );
      expect(find.text('Next step'), findsNothing);
    });

    testWidgets('a running night does not show it', (tester) async {
      await pumpPanel(
        tester,
        child: const NightOverviewTab(),
        overrides: panelOverrides(
          board: NightFixtures.running(),
          nextStep: stepFor(NextUseActionId.configurePlateSolver),
        ),
      );
      expect(find.text('Next step'), findsNothing);
    });

    testWidgets('its action goes to the step\'s screen', (tester) async {
      final router = await pumpPanel(
        tester,
        child: const NightOverviewTab(),
        overrides: panelOverrides(
          board: NightFixtures.ready(),
          nextStep: stepFor(NextUseActionId.configurePlateSolver),
        ),
      );
      await tester.tap(find.text('Review solving'));
      await tester.pumpAndSettle();
      expect(routerLocation(router), '/settings?section=plate-solving');
    });

    testWidgets('Not now puts the step aside for good', (tester) async {
      final container = ProviderContainer(
        overrides: <Override>[
          inMemoryDatabaseOverride(),
          ...panelOverrides(
            board: NightFixtures.ready(),
            nextStep: stepFor(NextUseActionId.frameTarget),
          ),
        ],
      );
      addTearDown(container.dispose);
      await pumpPanel(
        tester,
        child: const NightOverviewTab(),
        overrides: const <Override>[],
        container: container,
      );
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      final dismissed = await tester.runAsync(
        () => container
            .read(tutorialProgressDaoProvider)
            .watchDismissedPromptScreenIds()
            .first,
      );
      expect(dismissed, contains('next_use.frameTarget'));
    });
  });

  testWidgets('a checklist route action navigates', (tester) async {
    final router = await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: panelOverrides(board: NightFixtures.ready()),
    );

    await tester.tap(find.bySemanticsLabel('Add, Weather'));
    await tester.pumpAndSettle();
    expect(routerLocation(router), '/settings?section=weather-safety');
  });

  testWidgets('the guider row loops PHD2 and opens the Guide tab',
      (tester) async {
    final ops = FakePanelOps();
    final container = ProviderContainer(
      overrides: panelOverrides(board: NightFixtures.ready(), ops: ops),
    );
    addTearDown(container.dispose);
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: const <Override>[],
      container: container,
    );

    await tester.tap(find.bySemanticsLabel('Loop, Guider'));
    await tester.pump();
    expect(ops.calls, <String>['guiderLoop']);
    expect(container.read(nightPanelTabProvider), NightPanelTab.guide);
  });

  testWidgets('a failed loop stays on Overview and says why', (tester) async {
    final ops = FakePanelOps()..failWith = Exception('PHD2 is not running');
    final container = ProviderContainer(
      overrides: panelOverrides(board: NightFixtures.ready(), ops: ops),
    );
    addTearDown(container.dispose);
    await pumpPanel(
      tester,
      child: const NightOverviewTab(),
      overrides: const <Override>[],
      container: container,
    );

    await tester.tap(find.bySemanticsLabel('Loop, Guider'));
    await tester.pump();
    expect(
      find.text('PHD2 did not start looping: PHD2 is not running'),
      findsOneWidget,
    );
    expect(container.read(nightPanelTabProvider), NightPanelTab.overview);
    await settleToasts(tester);
  });
}
