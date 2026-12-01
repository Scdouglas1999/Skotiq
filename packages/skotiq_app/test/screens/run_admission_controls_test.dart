// Hand device controls on Imaging and Equipment follow the run's rule for
// hand commands up front: disabled with the run's reason while it runs, open
// while it is paused.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/equipment/widgets/connected_device_card.dart';
import 'package:skotiq_app/screens/imaging/widgets/focuser_controls.dart';
import 'package:skotiq_app/screens/imaging/widgets/rotator_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../harness/harness.dart';
import 'equipment/widgets/device_action_finder.dart';

const _runningFocuser =
    'A sequence is running. Pause it to move the focuser by hand.';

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
      rotatorStateProvider.overrideWith(_Rotator.new),
      equipmentRotatorCapabilitiesProvider('rotator-1').overrideWith(
        (ref) async => const RotatorCapabilities(canMoveAbsolute: true),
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
      find.text('A sequence is running. Pause it to turn the rotator by hand.'),
      findsOneWidget,
    );
  });
}
