// The planetarium tour's "FOV overlay" step spotlights the control that
// toggles the overlay. The toggle lives in the command bar's Tools menu, so
// the step points at Tools.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/planetarium/widgets/redesign/command_bar.dart';
import 'package:skotiq_app/tours/tour_target.dart';

import '../../harness/pump_app_screen.dart';

void main() {
  testWidgets('the FOV overlay tour step has a target in the command bar',
      (tester) async {
    await pumpAppScreen(
      tester,
      PlanetariumCommandBar(
        compact: false,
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
      size: const Size(1400, 200),
      settle: false,
    );
    await tester.pump();

    final target = find.byKey(TourTarget.planetariumFovToggle.key);
    expect(target, findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text('FOV indicator'), findsOneWidget);
  });
}
