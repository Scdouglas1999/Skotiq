import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/guiding/guiding_screen.dart';
import 'package:skotiq_app/utils/guider_state_label.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

class _GuiderConnected extends GuiderStateNotifier {
  _GuiderConnected(super.ref) {
    // ignore: invalid_use_of_protected_member
    state = const GuiderState(
      connectionState: DeviceConnectionState.connected,
      deviceId: builtinGuiderDeviceId,
      deviceName: 'Built-in guider',
      isGuiding: true,
    );
  }
}

void main() {
  testWidgets('the Guiding header chip takes the tone Tonight shows',
      (tester) async {
    await pumpAppScreen(
      tester,
      const GuidingScreen(),
      size: const Size(1280, 900),
      settle: false,
      extraOverrides: [
        guiderStateProvider.overrideWith(_GuiderConnected.new),
        phd2StateProvider.overrideWith((ref) => Phd2State.settling),
      ],
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final chip = tester.widget<SkotiqChip>(
      find.widgetWithText(SkotiqChip, 'Settling'),
    );
    expect(guiderStateLabel(Phd2State.settling).$2, MetricGridTone.warning);
    expect(chip.tone, ChipTone.warning);
  });

  test('every guider state has one chip tone, from the label table', () {
    const expected = {
      MetricGridTone.neutral: ChipTone.neutral,
      MetricGridTone.good: ChipTone.success,
      MetricGridTone.warning: ChipTone.warning,
      MetricGridTone.bad: ChipTone.error,
    };
    for (final state in Phd2State.values) {
      expect(
        guiderStateChipTone(state),
        expected[guiderStateLabel(state).$2],
        reason: '$state',
      );
    }
  });
}
