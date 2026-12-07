// A phone before the run shows its own board. Nothing the wide layouts show
// is lost: each setup tool has a tile, the plan's start buttons are on the
// plan card, and the six panel tabs and the plan column open in sheets.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/connection/link_status.dart';
import 'package:skotiq_app/screens/connection/rig_connect_entry.dart';
import 'package:skotiq_remote_protocol/client.dart' show DiscoveredServer;
import 'package:skotiq_app/screens/night_control/data/plan/night_header_provider.dart';
import 'package:skotiq_app/screens/night_control/data/plan/plan_progress_provider.dart';
import 'package:skotiq_app/screens/night_control/center/frame_stage.dart';
import 'package:skotiq_app/screens/night_control/center/manual_action_bar.dart';
import 'package:skotiq_app/screens/night_control/phone/phone_sections.dart';
import 'package:skotiq_core/providers.dart'
    show appObserverLocationProvider, isRemoteClientProvider;
import 'package:skotiq_app/screens/night_control/data/session/setup_steps_provider.dart';
import 'package:skotiq_app/services/night_actions/armed_start_provider.dart';
import 'package:skotiq_app/services/run_control/run_control.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_app/screens/night_control/night_control_layout.dart';
import 'package:skotiq_app/screens/night_control/phone/phone_tonight_board.dart';
import 'package:skotiq_app/screens/night_control/phone/phone_tonight_data.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'fixtures/night_fixtures.dart';
import 'night_screen_test_support.dart';

const Size _phone = Size(412, 900);

List<Override> _ready() => <Override>[
      ...nightScreenOverrides(NightScreenState.ready),
      phonePlanTargetsProvider.overrideWithValue(<PhonePlanTarget>[
        PhonePlanTarget(
          name: 'M74',
          raHours: 1.611,
          decDegrees: 15.783,
          start: NightFixtures.at(19, 2),
          filters: const <String>['Ha', 'OIII'],
          frames: 60,
        ),
      ]),
    ];

ChecklistItemVm _open(ChecklistItemId id, String title, String action) =>
    ChecklistItemVm(
      id: id,
      state: ChecklistItemState.attention,
      title: NightText(title),
      actionLabel: NightText(action),
    );

/// A rig with nothing set: no site, folder, profile, solver, weather or
/// alerts.
PhoneSetupVm _fresh() => PhoneSetupVm(
      steps: <PhoneSetupStep>[
        PhoneSetupStep(
          id: PhoneSetupStepId.site,
          done: false,
          item: _open(ChecklistItemId.site, 'nightSessionCheckSite',
              'nightSessionActionSetSite'),
        ),
        PhoneSetupStep(
          id: PhoneSetupStepId.folder,
          done: false,
          item: _open(ChecklistItemId.disk, 'nightSessionCheckDisk',
              'nightSessionActionChoose'),
        ),
        PhoneSetupStep(
          id: PhoneSetupStepId.equipment,
          done: false,
          item: _open(ChecklistItemId.camera, 'nightSessionCheckCamera',
              'nightSessionActionConnect'),
        ),
        PhoneSetupStep(
          id: PhoneSetupStepId.solver,
          done: false,
          item: _open(ChecklistItemId.solver, 'nightSessionCheckSolver',
              'nightSessionActionSetUp'),
        ),
        PhoneSetupStep(
          id: PhoneSetupStepId.weather,
          done: false,
          item: _open(ChecklistItemId.weather, 'nightSessionCheckWeather',
              'nightSessionActionAdd'),
        ),
        PhoneSetupStep(
          id: PhoneSetupStepId.alerts,
          done: false,
          item: _open(ChecklistItemId.alerts, 'nightSessionCheckAlerts',
              'nightSessionActionTurnOn'),
        ),
      ],
      rest: const <ChecklistItemVm>[],
    );

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find
        .descendant(
          of: find.byType(PhoneTonightBoard),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pump();
}

void main() {
  testWidgets('a phone with a plan loaded shows the board, not the columns', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(PhoneTonightBoard), findsOneWidget);
    expect(find.byType(NightControlLayout), findsNothing);
    // The panel tabs wait in a sheet.
    expect(find.byType(PanelTabStrip), findsNothing);
    expect(find.byKey(const ValueKey<String>('phonePlanCard')), findsOneWidget);
    expect(find.text('M74'), findsWidgets);
    await unmountNightShell(tester);
  });

  testWidgets('every setup tool and the site have a tile', (tester) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: _phone,
    );
    for (final id in NightSetupStepId.values) {
      final tile = find.byKey(ValueKey<String>('phoneTool.${id.name}'));
      await _scrollTo(tester, tile);
      expect(tile, findsOneWidget, reason: id.name);
    }
    expect(
        find.byKey(const ValueKey<String>('phoneTool.site')), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('the panel opens in a sheet with all six tabs', (tester) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: _phone,
    );
    final row = find.byKey(const ValueKey<String>('phoneMore.panel'));
    await _scrollTo(tester, row);
    await tester.tap(row);
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.byType(PanelTabStrip), findsOneWidget);
    for (final label in <String>[
      'Overview',
      'Camera',
      'Focus',
      'Mount',
      'Guide',
      'Solve',
    ]) {
      expect(
        find.descendant(
          of: find.byType(PanelTabStrip),
          matching: find.text(label),
        ),
        findsOneWidget,
        reason: label,
      );
    }
    await unmountNightShell(tester);
  });

  testWidgets('asking Tonight for a panel tab opens the sheet at that tab', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: _phone,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PhoneTonightBoard)),
    );
    container.read(nightPanelTabProvider.notifier).state = NightPanelTab.mount;
    container.read(nightPanelRevealProvider.notifier).state++;
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byType(PanelTabStrip), findsOneWidget);
    expect(container.read(nightPanelTabProvider), NightPanelTab.mount);
    await unmountNightShell(tester);
  });

  testWidgets('the plan column opens in a sheet', (tester) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: _phone,
    );
    final row = find.byKey(const ValueKey<String>('phoneMore.plan'));
    await _scrollTo(tester, row);
    await tester.tap(row);
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.text('Steps'), findsWidgets);
    await unmountNightShell(tester);
  });

  testWidgets('a fresh rig leads with the six setup steps', (tester) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        phoneSetupProvider.overrideWithValue(_fresh()),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Set up your rig'), findsOneWidget);
    expect(find.text('0 of 6'), findsOneWidget);
    for (final id in PhoneSetupStepId.values) {
      final step = find.byKey(ValueKey<String>('phoneSetup.${id.name}'));
      await _scrollTo(tester, step);
      expect(step, findsOneWidget, reason: id.name);
    }
    await unmountNightShell(tester);
  });

  testWidgets('a narrow phone with large text lays out whole', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
      size: const Size(320, 700),
    );
    expect(tester.takeException(), isNull);
    final last = find.byKey(const ValueKey<String>('phoneMore.plan'));
    await _scrollTo(tester, last);
    expect(tester.takeException(), isNull);
    await unmountNightShell(tester);
  });

  testWidgets('an armed start shows its time and Cancel on the plan card', (
    tester,
  ) async {
    final armedAt = NightFixtures.at(19, 2);
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.armed),
        nightHeaderProvider.overrideWithValue(
          NightHeaderVm(
            phase: NightRunPhase.armed,
            planName: 'M74 Plan',
            armedStartAt: armedAt,
            startAtDark: const RunControl.enabled(),
            startNow: const RunControl.enabled(),
          ),
        ),
        nightAstroDarkProvider.overrideWithValue(armedAt.toUtc()),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(PhoneTonightBoard), findsOneWidget);
    // Now is 18:36 on the ready board.
    expect(find.text('Starts at dark · 19:02 · in 26m'), findsOneWidget);
    expect(find.textContaining('18° below the horizon'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('phoneCancelArmed')), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('phoneStartAtDark')), findsNothing);
    expect(find.byKey(const ValueKey<String>('phoneStartNow')), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('an armed start away from dark says only its time', (
    tester,
  ) async {
    final armedAt = NightFixtures.at(20, 0);
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightRunPhaseProvider.overrideWithValue(NightRunPhase.armed),
        nightHeaderProvider.overrideWithValue(
          NightHeaderVm(
            phase: NightRunPhase.armed,
            planName: 'M74 Plan',
            armedStartAt: armedAt,
            startAtDark: const RunControl.enabled(),
            startNow: const RunControl.enabled(),
          ),
        ),
        nightAstroDarkProvider
            .overrideWithValue(NightFixtures.at(19, 2).toUtc()),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(find.text('Starts at 20:00 · in 1h 24m'), findsOneWidget);
    expect(find.textContaining('18° below the horizon'), findsNothing);
    await unmountNightShell(tester);
  });

  testWidgets('an open sheet closes when the run starts', (tester) async {
    final phase = StateProvider<NightRunPhase>((_) => NightRunPhase.ready);
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightRunPhaseProvider.overrideWith((ref) => ref.watch(phase)),
      ],
      railCollapsed: true,
      size: _phone,
    );
    final row = find.byKey(const ValueKey<String>('phoneMore.panel'));
    await _scrollTo(tester, row);
    await tester.tap(row);
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byType(PanelTabStrip), findsOneWidget);
    ProviderScope.containerOf(tester.element(find.byType(PanelTabStrip)))
        .read(phase.notifier)
        .state = NightRunPhase.running;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.byType(PhoneTonightBoard), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    await unmountNightShell(tester);
  });

  testWidgets('a tab asked for before Tonight was built opens on arrival', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightPanelRevealProvider.overrideWith((ref) => 1),
      ],
      railCollapsed: true,
      size: _phone,
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byType(PanelTabStrip), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('with no plan the board offers what to image', (tester) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightPlanProgressProvider.overrideWithValue(null),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('phonePlanCard')), findsNothing);
    expect(find.byKey(const ValueKey<String>('phoneMore.plan')), findsNothing);
    final picks = find.byType(PhoneWhatToImage);
    await _scrollTo(tester, picks);
    expect(
      find.descendant(of: picks, matching: find.text('Open a saved sequence')),
      findsOneWidget,
    );
    await unmountNightShell(tester);
  });

  testWidgets('the camera section has Snapshot, Loop and the tools', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightStageImageProvider.overrideWithValue(starField()),
      ],
      railCollapsed: true,
      size: _phone,
    );
    final snapshot = find.byKey(const ValueKey<String>('phoneSnapshot'));
    await _scrollTo(tester, snapshot);
    expect(snapshot, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('phoneLoop')), findsOneWidget);
    expect(find.byType(ManualActionBar), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmountNightShell(tester);
  });

  testWidgets('a phone linked to nothing says so in the header', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        isRemoteClientProvider.overrideWithValue(true),
        phoneHostIdentityProvider.overrideWithValue(null),
        linkStatusProvider
            .overrideWithValue(RemoteConnectionStatus.notConnected),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('This computer'), findsNothing);
    expect(find.textContaining('Not connected'), findsWidgets);
    await unmountNightShell(tester);
  });

  testWidgets('the host pill opens the connection sheet', (tester) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        isRemoteClientProvider.overrideWithValue(true),
        linkStatusProvider
            .overrideWithValue(RemoteConnectionStatus.notAnswering),
      ],
      railCollapsed: true,
      size: _phone,
    );
    final pill = find.byKey(const ValueKey<String>('phoneHostPill'));
    expect(pill, findsOneWidget);
    expect(
      tester.getSize(pill).height,
      greaterThanOrEqualTo(SkotiqTokens.minTouchTarget),
    );
    await tester.tap(pill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Connection status'), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('a refused start names its button beside one that can start', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightHeaderProvider.overrideWithValue(
          const NightHeaderVm(
            phase: NightRunPhase.ready,
            planName: 'M74 Plan',
            startAtDark: RunControl.enabled(),
            startNow: RunControl.disabled(NightText('ncPlanConnectCamera')),
          ),
        ),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Start now: Connect the camera first'), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('a phone linked to nothing asks for the link, not setup', (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        phoneNoHostProvider.overrideWithValue(true),
        phoneSetupProvider.overrideWithValue(_fresh()),
        rigBrowserProvider.overrideWithValue(
          () => Stream<List<DiscoveredServer>>.value(const []),
        ),
      ],
      railCollapsed: true,
      size: _phone,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('phoneLinkCard')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('phoneLink')), findsOneWidget);
    expect(find.text('Set up your rig'), findsNothing);
    expect(find.byType(PhoneGetReady), findsNothing);
    // The panel and the plan stay reachable.
    final more = find.byKey(const ValueKey<String>('phoneMore.panel'));
    await _scrollTo(tester, more);
    expect(more, findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('the link card lists a computer found on the network', (
    tester,
  ) async {
    DiscoveredServer? linked;
    final server = DiscoveredServer(
      host: '192.168.1.22',
      webPort: 8099,
      name: 'nslaptop',
      platform: 'windows',
    );
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        phoneNoHostProvider.overrideWithValue(true),
        phoneSetupProvider.overrideWithValue(_fresh()),
        rigBrowserProvider.overrideWithValue(
          () => Stream<List<DiscoveredServer>>.value(
            <DiscoveredServer>[server],
          ),
        ),
        linkFoundRigProvider.overrideWith(
          (ref) => (_, found) => linked = found,
        ),
      ],
      railCollapsed: true,
      size: _phone,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('nslaptop'), findsOneWidget);
    expect(find.text('Other ways to link'), findsOneWidget);
    expect(
        find.byKey(const ValueKey<String>('phoneLinkLooking')), findsNothing);
    await tester
        .tap(find.byKey(const ValueKey<String>('phoneLinkFound.192.168.1.22')));
    expect(linked, same(server));
    await unmountNightShell(tester);
  });

  testWidgets('the link card says when the network has none, and looks again',
      (tester) async {
    var looks = 0;
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        phoneNoHostProvider.overrideWithValue(true),
        phoneSetupProvider.overrideWithValue(_fresh()),
        rigBrowserProvider.overrideWithValue(() {
          looks++;
          return Stream<List<DiscoveredServer>>.value(const []);
        }),
      ],
      railCollapsed: true,
      size: _phone,
    );
    await tester.pump();
    expect(find.text('None found on this network.'), findsOneWidget);
    expect(find.text('Link to your imaging computer'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('phoneLinkLookAgain')));
    await tester.pump();
    expect(looks, 2);
    await unmountNightShell(tester);
  });

  testWidgets(
      'a phone with no host says picks need the link, and can use its location',
      (
    tester,
  ) async {
    await pumpNightShell(
      tester,
      overrides: <Override>[
        ..._ready(),
        nightPlanProgressProvider.overrideWithValue(null),
        phoneNoHostProvider.overrideWithValue(true),
        appObserverLocationProvider.overrideWithValue(null),
        rigBrowserProvider.overrideWithValue(
          () => Stream<List<DiscoveredServer>>.value(const []),
        ),
      ],
      railCollapsed: true,
      size: _phone,
    );
    final locate = find.byKey(const ValueKey<String>('phoneImageLocate'));
    await _scrollTo(tester, locate);
    expect(locate, findsOneWidget);
    expect(find.text('Search for a place instead'), findsOneWidget);
    // The ranking needs the imaging computer: no button leads to it.
    expect(
        find.textContaining('ranked on the imaging computer'), findsOneWidget);
    expect(find.text('Open a saved sequence'), findsNothing);
    expect(find.text("Image tonight's best target"), findsNothing);
    await unmountNightShell(tester);
  });

  for (final (size, scale) in const <(Size, double)>[
    (Size(960, 411), 1),
    (Size(854, 360), 1.3),
  ]) {
    testWidgets(
        'a phone on its side, ${size.width.toInt()}x${size.height.toInt()} at '
        '${scale}x text: one header line and two columns', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpNightShell(
        tester,
        overrides: _ready(),
        railCollapsed: true,
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(PhoneTonightBoard), findsOneWidget);

      // The title and the date share a line.
      final title = tester.getRect(
        find
            .descendant(
              of: find.byType(PhoneTonightBoard),
              matching: find.text('Tonight'),
            )
            .first,
      );
      final date = tester.getRect(
        find
            .descendant(
              of: find.byType(PhoneTonightBoard),
              matching: find.textContaining(RegExp(r'^\w{3}, \w{3} \d+$')),
            )
            .first,
      );
      expect(date.left, greaterThan(title.right));
      expect((date.center.dy - title.center.dy).abs(), lessThan(12));

      // The night and the plan on the left; the tools on the right, from
      // the top of the board.
      final night = tester.getRect(find.text('The night'));
      final plan =
          tester.getRect(find.byKey(const ValueKey<String>('phonePlanCard')));
      expect(plan.left, night.left);
      final panel = find.byKey(const ValueKey<String>('phoneMore.panel'));
      await _scrollTo(tester, panel);
      expect(tester.getRect(panel).left, greaterThan(plan.right));
      expect(tester.takeException(), isNull);
      await unmountNightShell(tester);
    });
  }

  for (final (name, extra, leadKey) in <(String, List<Override>, String)>[
    (
      'a fresh rig',
      <Override>[phoneSetupProvider.overrideWithValue(_fresh())],
      'phoneSetup.site',
    ),
    (
      'a phone linked to nothing',
      <Override>[
        phoneNoHostProvider.overrideWithValue(true),
        phoneSetupProvider.overrideWithValue(_fresh()),
        rigBrowserProvider.overrideWithValue(
          () => Stream<List<DiscoveredServer>>.value(const []),
        ),
      ],
      'phoneLinkCard',
    ),
  ]) {
    testWidgets('$name on its side lays out in two columns', (tester) async {
      await pumpNightShell(
        tester,
        overrides: <Override>[..._ready(), ...extra],
        railCollapsed: true,
        size: const Size(854, 360),
      );
      expect(tester.takeException(), isNull);
      final lead = find.byKey(ValueKey<String>(leadKey));
      expect(lead, findsOneWidget);
      final panel = find.byKey(const ValueKey<String>('phoneMore.panel'));
      await _scrollTo(tester, panel);
      expect(
          tester.getRect(panel).left, greaterThan(tester.getRect(lead).right));
      expect(tester.takeException(), isNull);
      await unmountNightShell(tester);
    });
  }

  testWidgets('during a run a phone keeps the run layout', (tester) async {
    await pumpNightShell(
      tester,
      overrides: nightScreenOverrides(NightScreenState.running),
      railCollapsed: true,
      size: _phone,
    );
    expect(find.byType(PhoneTonightBoard), findsNothing);
    expect(find.byType(NightControlLayout), findsOneWidget);
    await unmountNightShell(tester);
  });

  testWidgets('a wide window before a run keeps the columns', (tester) async {
    await pumpNightShell(
      tester,
      overrides: _ready(),
      railCollapsed: true,
    );
    expect(find.byType(PhoneTonightBoard), findsNothing);
    expect(find.byType(NightControlLayout), findsOneWidget);
    await unmountNightShell(tester);
  });
}
