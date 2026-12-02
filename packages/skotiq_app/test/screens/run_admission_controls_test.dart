// Hand device controls on Imaging and Equipment follow the run's rule for
// hand commands up front: disabled with the run's reason while it runs, open
// while it is paused.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/equipment/widgets/connected_device_card.dart';
import 'package:skotiq_app/screens/imaging/tabs/mount_tab.dart';
import 'package:skotiq_app/screens/imaging/widgets/filter_wheel_selector.dart';
import 'package:skotiq_app/screens/imaging/widgets/focus_panel.dart';
import 'package:skotiq_app/screens/imaging/widgets/focuser_controls.dart';
import 'package:skotiq_app/screens/imaging/widgets/rotator_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../harness/harness.dart';
import 'equipment/widgets/device_action_finder.dart';
import 'night_control/panel/scope_panel_test_support.dart'
    show PanelMountNotifier, kFullMount, kMountId, kTrackingMount;

const _runningFocuser =
    'A sequence is running. Pause it to move the focuser by hand.';
const _runningFilter =
    'A sequence is running. Pause it to change the filter by hand.';
const _runningRotator =
    'A sequence is running. Pause it to turn the rotator by hand.';
const _runningSlew =
    'A sequence is running. Pause it to slew the mount by hand.';

class _Wheel extends FilterWheelStateNotifier {
  _Wheel(super.ref) {
    state = const FilterWheelState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'wheel-1',
      deviceName: 'Wheel',
      currentPosition: 0,
      filterNames: ['L', 'R', 'G'],
    );
  }
}

class _Focuser extends FocuserStateNotifier {
  _Focuser(super.ref) {
    state = const FocuserState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'focuser-1',
      deviceName: 'Focuser',
      position: 1000,
      isAbsolute: true,
    );
  }
}

class _Rotator extends RotatorStateNotifier {
  _Rotator(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const RotatorState(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'rotator-1',
      deviceName: 'Rotator',
      position: 10,
    );
  }
}

Future<void> _pump(
  WidgetTester tester,
  Widget screen,
  SequenceExecutionState run,
) async {
  await pumpAppScreen(
    tester,
    screen,
    settle: false,
    extraOverrides: [
      focuserStateProvider.overrideWith(_Focuser.new),
      filterWheelStateProvider.overrideWith(_Wheel.new),
      mountStateProvider
          .overrideWith((ref) => PanelMountNotifier(ref, kTrackingMount)),
      equipmentMountCapabilitiesProvider(kMountId)
          .overrideWith((ref) async => kFullMount),
      rotatorStateProvider.overrideWith(_Rotator.new),
      equipmentRotatorCapabilitiesProvider('rotator-1').overrideWith(
        (ref) async =>
            const RotatorCapabilities(canMoveAbsolute: true, canHalt: true),
      ),
      runRecordProvider.overrideWith(
        (ref) => RunRecordNotifier(ref, RunRecord(lifecycle: run)),
      ),
    ],
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 25));
  }
}

bool _stepEnabled(WidgetTester tester) =>
    tester
        .widget<InkWell>(
          find.descendant(
            of: find.bySemanticsLabel(RegExp('Move in|$_runningFocuser')).first,
            matching: find.byType(InkWell),
          ),
        )
        .onTap !=
    null;

void main() {
  testWidgets('a running run disables the Imaging focuser steps and says why',
      (tester) async {
    await _pump(
      tester,
      const FocuserControls(compact: true),
      SequenceExecutionState.running,
    );
    expect(_stepEnabled(tester), isFalse);
    expect(find.byTooltip(_runningFocuser), findsWidgets);
  });

  testWidgets('a paused run leaves the Imaging focuser steps open',
      (tester) async {
    await _pump(
      tester,
      const FocuserControls(compact: true),
      SequenceExecutionState.paused,
    );
    expect(_stepEnabled(tester), isTrue);
  });

  testWidgets('a running run disables the Equipment Move to… and says why',
      (tester) async {
    await _pump(
      tester,
      const ConnectedDeviceCard(type: DeviceType.focuser),
      SequenceExecutionState.running,
    );
    await expectDeviceAction(tester, 'Move to…', enabled: false);
    expect(
      find.byWidgetPredicate(
        (w) => w is SkotiqTooltip && w.message == _runningFocuser,
      ),
      findsOneWidget,
    );
  });

  testWidgets('a running run says why the Imaging rotator cannot move',
      (tester) async {
    await _pump(
      tester,
      const RotatorPanel(colors: SkotiqColors.dark),
      SequenceExecutionState.running,
    );
    expect(
      find.text(_runningRotator),
      findsOneWidget,
    );
  });

  Finder skotiqTooltip(String message) => find.byWidgetPredicate(
        (w) => w is SkotiqTooltip && w.message == message,
      );

  for (final (run, refused) in [
    (SequenceExecutionState.running, true),
    (SequenceExecutionState.paused, false),
  ]) {
    final when = refused ? 'a running run' : 'a paused run';

    testWidgets('$when and the Imaging filter selector', (tester) async {
      await _pump(tester, const FilterWheelSelector(), run);
      final chip = tester.widget<ChoiceChip>(find.byType(ChoiceChip).at(1));
      expect(chip.onSelected == null, refused);
      expect(find.byTooltip(_runningFilter),
          refused ? findsOneWidget : findsNothing);
    });

    testWidgets('$when and the Imaging Go To Position', (tester) async {
      await _pump(tester, const FocusPanel(colors: SkotiqColors.dark), run);
      expect(
          find.text(_runningFocuser), refused ? findsOneWidget : findsNothing);
    });

    testWidgets('$when and the Imaging mount Slew', (tester) async {
      await _pump(tester, const MountTab(), run);
      // The reason line under Slew and the move pad's own.
      expect(
          find.text(_runningSlew), refused ? findsNWidgets(2) : findsNothing);
    });

    testWidgets('$when and the Equipment filter dropdown', (tester) async {
      await _pump(
        tester,
        const ConnectedDeviceCard(type: DeviceType.filterWheel),
        run,
      );
      expect(
        skotiqTooltip(_runningFilter),
        refused ? findsOneWidget : findsNothing,
      );
    });

    testWidgets('$when and the Equipment Rotate to…', (tester) async {
      await _pump(
        tester,
        const ConnectedDeviceCard(type: DeviceType.rotator),
        run,
      );
      await expectDeviceAction(tester, 'Rotate to…', enabled: !refused);
      expect(
        skotiqTooltip(_runningRotator),
        refused ? findsOneWidget : findsNothing,
      );
    });
  }

  // Home and tracking belong to a loaded run, as on Tonight's Mount tab.
  const runOwns = 'The run controls this while it is loaded';
  for (final (run, refused) in [
    (SequenceExecutionState.paused, true),
    (SequenceExecutionState.idle, false),
  ]) {
    final when = refused ? 'a loaded run' : 'no run';

    testWidgets('$when and the Equipment Home and Track', (tester) async {
      await _pump(
          tester, const ConnectedDeviceCard(type: DeviceType.mount), run);
      await expectDeviceAction(tester, 'Home', enabled: !refused);
      await expectDeviceAction(tester, 'Stop Tracking', enabled: !refused);
      // The inline one says why; one behind the menu is only disabled.
      expect(skotiqTooltip(runOwns), refused ? findsWidgets : findsNothing);
    });

    testWidgets('$when and the Imaging Home and tracking', (tester) async {
      await _pump(tester, const MountTab(), run);
      for (final label in ['Home', 'Stop tracking']) {
        final button = tester.widget<SkotiqButton>(
          find.widgetWithText(SkotiqButton, label),
        );
        expect(button.onPressed == null, refused, reason: label);
      }
      expect(
        find.byWidgetPredicate(
          (w) => w is SkotiqButton && w.semanticsHint == runOwns,
        ),
        refused ? findsNWidgets(2) : findsNothing,
      );
    });
  }
}
