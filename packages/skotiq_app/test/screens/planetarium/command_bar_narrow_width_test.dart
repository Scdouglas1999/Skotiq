// The planetarium command bar fits a phone-width window.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/planetarium/widgets/redesign/command_bar.dart';

import '../../harness/pump_app_screen.dart';

void main() {
  for (final width in [400.0, 360.0]) {
    testWidgets('the compact bar fits ${width.toInt()} px', (tester) async {
      await pumpAppScreen(
        tester,
        Align(
          alignment: Alignment.topCenter,
          child: PlanetariumCommandBar(
            compact: true,
            layersOpen: false,
            panelOpen: false,
            showFov: false,
            onToggleLayers: () {},
            onTogglePanel: () {},
            onOpenSearch: () {},
            onToggleFov: () {},
            onResetView: () {},
            onExportChart: () {},
          ),
        ),
        size: Size(width, 800),
        settle: false,
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }
}
