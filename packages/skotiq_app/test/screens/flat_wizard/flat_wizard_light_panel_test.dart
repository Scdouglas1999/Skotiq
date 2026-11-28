// The Flat wizard's Light panel: the light source choice, the panel's state as
// the run reads it, and each filter's found brightness and note in the
// results, at desktop and phone widths.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/flat_wizard/flat_wizard_screen.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../../harness/harness.dart';

Future<HarnessHandle> _pump(
  WidgetTester tester, {
  bool panel = true,
  Size size = const Size(1600, 900),
}) async {
  final handle = await pumpAppScreen(
    tester,
    const FlatWizardScreen(),
    size: size,
    settle: false,
    extraOverrides: [flatPanelAvailableProvider.overrideWithValue(panel)],
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return handle;
}

void _showRun(HarnessHandle handle) {
  final notifier = handle.container.read(flatWizardProvider.notifier);
  notifier.state = notifier.state.copyWith(
    panel: const FlatPanelView(
      name: 'Gemini FlatPanel',
      cover: CoverStatus.closed,
      light: CalibratorStatus.ready,
      brightness: 186,
      maxBrightness: 255,
      activity: 'Setting brightness 186',
    ),
    filterSettings: const [
      FlatFilterSettings(
        filterName: 'L',
        filterPosition: 0,
        panelBrightness: 186,
        calibratedExposure: 1,
        currentAdu: 32500,
        status: FilterCalibrationStatus.complete,
        note: 'Brightness 186 of 255 at 1 s.',
      ),
      FlatFilterSettings(
        filterName: 'Ha',
        filterPosition: 1,
        panelBrightness: 255,
        status: FilterCalibrationStatus.failed,
        note: 'The panel is too dim: raise the longest exposure.',
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a connected panel is the light source and shows its state',
      (tester) async {
    final handle = await _pump(tester);
    _showRun(handle);
    handle.container
        .read(flatWizardProvider.notifier)
        .setMode(FlatWizardMode.batch);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Flat panel'), findsOneWidget);
    expect(find.text('Panel exposure'), findsOneWidget);
    expect(find.text('Open the cover'), findsOneWidget);
    expect(find.text('Gemini FlatPanel'), findsOneWidget);
    expect(find.text('Closed'), findsOneWidget);
    expect(find.text('On at 186 of 255'), findsOneWidget);
    expect(find.text('Setting brightness 186'), findsOneWidget);
    expect(find.textContaining('Brightness 186 · 1 s'), findsOneWidget);
    expect(find.text('Brightness 186 of 255 at 1 s.'), findsOneWidget);
    expect(
      find.text('The panel is too dim: raise the longest exposure.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing a light already on hides the panel settings',
      (tester) async {
    final handle = await _pump(tester);

    handle.container
        .read(flatWizardProvider.notifier)
        .setLightSource(FlatLightSource.manual);
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      handle.container.read(flatWizardProvider).globalSettings.lightSource,
      FlatLightSource.manual,
    );
    expect(find.text('Panel exposure'), findsNothing);
  });

  testWidgets('a panel choice without a panel says what to do', (tester) async {
    final handle = await _pump(tester, panel: false);
    handle.container
        .read(flatWizardProvider.notifier)
        .setLightSource(FlatLightSource.panel);
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      find.textContaining('No flat panel is connected', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('sky flats have no light panel', (tester) async {
    final handle = await _pump(tester);
    handle.container
        .read(flatWizardProvider.notifier)
        .setMode(FlatWizardMode.skyFlats);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Light source'), findsNothing);
  });

  testWidgets('the panel state fits a phone', (tester) async {
    final handle = await _pump(tester, size: const Size(390, 844));
    _showRun(handle);
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.text('On at 186 of 255'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('On at 186 of 255'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
