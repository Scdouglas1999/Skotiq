// The action bar: what pressing a button does, why a disabled one is
// disabled, Cancel while busy, and how the hint and sub-labels fold.
import 'package:flutter/material.dart';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import 'package:skotiq_core/models.dart'
    show PolarAlignPhase, PolarAlignmentState;
import 'package:skotiq_core/providers.dart'
    show
        LinkedManualAction,
        PolarAlignmentStateNotifier,
        linkedManualActionProvider,
        polarAlignmentStateProvider;
import 'package:skotiq_app/screens/night_control/center/manual_action_bar.dart';
import 'package:skotiq_app/screens/night_control/night_control_contracts.dart';
import 'package:skotiq_core/bridge_events.dart' show PolarAlignStep;

import '../fixtures/night_fixtures.dart';
import 'center_test_support.dart';

void main() {
  testWidgets('pressing an action opens its panel tab and starts nothing',
      (tester) async {
    final api = FakeNightActionApi();
    final container = await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running(), api: api),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(container.read(nightPanelTabProvider), NightPanelTab.overview);

    await tester.tap(find.text('Autofocus'));
    await tester.pump();
    expect(container.read(nightPanelTabProvider), NightPanelTab.focus);

    await tester.ensureVisible(find.text('Dither'));
    await tester.pump();
    await tester.tap(find.text('Dither'));
    await tester.pump();
    expect(container.read(nightPanelTabProvider), NightPanelTab.guide);
    expect(api.ran, isEmpty);
  });

  testWidgets('an action that cannot run gives its reason and opens its tab',
      (tester) async {
    final handle = tester.ensureSemantics();
    final api = FakeNightActionApi();
    final container = await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running(), api: api),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    const reason =
        "The run's meridian trigger owns flips · Opens the Mount tab";
    final flip = find.bySemanticsLabel('Flip now');
    expect(flip, findsOneWidget);
    final data = tester.getSemantics(flip).getSemanticsData();
    expect(data.hint, reason);
    expect(data.flagsCollection.isEnabled, Tristate.isTrue);
    expect(
      find.byWidgetPredicate((w) => w is Tooltip && w.message == reason),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text('Flip now'));
    await tester.pump();
    await tester.tap(find.text('Flip now'));
    await tester.pump();
    expect(api.ran, isEmpty);
    expect(container.read(nightPanelTabProvider), NightPanelTab.mount);
    handle.dispose();
  });

  testWidgets('every button says which tab it opens', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running()),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    for (final (label, tab) in <(String, String)>[
      ('Snapshot', 'Camera'),
      ('Autofocus', 'Focus'),
      ('Solve & sync', 'Solve'),
      ('Center', 'Solve'),
    ]) {
      final button = find.bySemanticsLabel(RegExp('^${RegExp.escape(label)}'));
      expect(button, findsOneWidget, reason: label);
      expect(
        tester.getSemantics(button).getSemanticsData().hint,
        endsWith('Opens the $tab tab'),
        reason: label,
      );
    }
    handle.dispose();
  });

  testWidgets('the running action is marked and Cancel shows while busy',
      (tester) async {
    final api = FakeNightActionApi();
    final board = NightFixtures.autofocus();
    await pumpCenter(
      tester,
      centerOverrides(board, api: api),
      child:
          const Align(alignment: Alignment.topLeft, child: ManualActionBar()),
      size: const Size(1000, 80),
      theme: SkotiqTheme.dark.copyWith(platform: TargetPlatform.android),
    );
    expect(find.text('running'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.pump();
    final cancel = find.ancestor(
      of: find.text('Cancel'),
      matching: find.byType(InkWell),
    );
    final rect = tester.getRect(cancel);
    expect(
        rect.shortestSide, greaterThanOrEqualTo(SkotiqTokens.minTouchTarget));
    await tester.tapAt(rect.bottomCenter - const Offset(0, 1));
    await tester.pump();
    expect(api.cancels, 1);
  });

  testWidgets('no Cancel when nothing is busy', (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running()),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(find.text('Cancel'), findsNothing);
  });

  testWidgets('wide: the hint is text and sub-labels show', (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running()),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(
      find.text('Each button opens its tab · actions pause the run'),
      findsOneWidget,
    );
    expect(find.text('5 s'), findsOneWidget);
  });

  testWidgets('744: the hint folds into an info icon and sub-labels hide',
      (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.running()),
      child: const ManualActionBar(),
      size: const Size(744, ManualActionBar.height),
    );
    expect(
      find.text('Each button opens its tab · actions pause the run'),
      findsNothing,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Tooltip &&
            (w.message ?? '').startsWith(
              'Each button opens its tab · actions pause the run',
            ),
      ),
      findsOneWidget,
    );
    expect(find.text('5 s'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('before a run the hint says each button opens its tab',
      (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.ready()),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(
      find.text('Nothing is running · each button opens its tab'),
      findsOneWidget,
    );
    // Tracking and the cooler live in the Mount and Camera tabs.
    expect(find.text('Track'), findsNothing);
    expect(find.text('Cooler'), findsNothing);
  });

  testWidgets(
      'before a run, an action under way is named, not "Nothing is '
      'running"', (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(
        NightFixtures.ready(),
        actionState: const ManualActionState(
          phase: ManualActionPhase.running,
          active: ManualActionId.autofocus,
        ),
      ),
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(find.text('Autofocus is running'), findsOneWidget);
    expect(find.textContaining('Nothing is running'), findsNothing);
  });

  testWidgets('an action running in the linked window is named in the hint',
      (tester) async {
    await pumpCenter(
      tester,
      [
        ...centerOverrides(NightFixtures.ready()),
        linkedManualActionProvider.overrideWith(
          (ref) => LinkedManualAction(
            action: 'autofocus',
            since: DateTime.now(),
          ),
        ),
      ],
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(
      find.text('Autofocus is running · started in another window'),
      findsOneWidget,
    );
  });

  testWidgets('a linked action with no word for too long is not shown',
      (tester) async {
    await pumpCenter(
      tester,
      [
        ...centerOverrides(NightFixtures.ready()),
        linkedManualActionProvider.overrideWith(
          (ref) => LinkedManualAction(
            action: 'autofocus',
            since: DateTime.now().subtract(const Duration(hours: 1)),
          ),
        ),
      ],
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(
      find.text('Nothing is running · each button opens its tab'),
      findsOneWidget,
    );
  });

  // A polar alignment runs outside the plan; the bar must not say "Nothing is
  // running" through it.
  testWidgets('a polar alignment run is named in the hint', (tester) async {
    await pumpCenter(
      tester,
      [
        ...centerOverrides(NightFixtures.ready()),
        polarAlignmentStateProvider.overrideWith(
          (ref) => _FixedPolar(
            ref,
            const PolarAlignmentState(
              phase: PolarAlignPhase.measuring,
              currentPoint: 2,
              statusMessage: 'Capturing point 2/3...',
              step: PolarAlignStep.capture,
            ),
          ),
        ),
      ],
      child: const ManualActionBar(),
      size: const Size(1000, ManualActionBar.height),
    );
    expect(
      find.text('Polar alignment is running · Capturing point 2 of 3'),
      findsOneWidget,
    );
    expect(find.textContaining('Nothing is running'), findsNothing);
  });
  testWidgets(
      'every bar button, Live stack and Cancel too, is the small button with '
      'the button radius', (tester) async {
    await pumpCenter(
      tester,
      centerOverrides(NightFixtures.autofocus(), api: FakeNightActionApi()),
      child:
          const Align(alignment: Alignment.topLeft, child: ManualActionBar()),
      size: const Size(1600, ManualActionBar.height),
      theme: SkotiqTheme.dark.copyWith(platform: TargetPlatform.linux),
    );
    for (final label in <String>[
      'Snapshot',
      'Autofocus',
      'Live stack',
      'Cancel'
    ]) {
      final face = find
          .ancestor(
            of: find.text(label),
            matching: find.byType(Material),
          )
          .first;
      expect(tester.getSize(face).height, SkotiqTokens.buttonHeightSm,
          reason: label);
      final shape =
          tester.widget<Material>(face).shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, SkotiqTokens.borderRadiusButton,
          reason: label);
    }
  });
}

class _FixedPolar extends PolarAlignmentStateNotifier {
  _FixedPolar(super.ref, PolarAlignmentState fixed) {
    // ignore: invalid_use_of_protected_member
    state = fixed;
  }
}
