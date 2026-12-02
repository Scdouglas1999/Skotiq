// The Binning field shows the binning a capture will ask for, the same value
// Tonight shows, even when this camera does not offer it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/capture_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

Future<void> _pump(WidgetTester tester, int bin) async {
  await pumpAppScreen(
    tester,
    const Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 280,
        height: 900,
        child: CapturePanel(colors: SkotiqColors.dark),
      ),
    ),
    size: const Size(600, 900),
    settle: false,
    extraOverrides: [
      exposureSettingsProvider.overrideWith(
        (ref) => ExposureSettings(
          exposureTime: 30,
          gain: 100,
          offset: 50,
          binningX: bin,
          binningY: bin,
        ),
      ),
      cameraBinningOptionsProvider.overrideWith(
        (ref, id) => const ['1x1', '2x2'],
      ),
    ],
  );
  await tester.pump();
}

SkotiqDropdown _binning(WidgetTester tester) => tester.widget<SkotiqDropdown>(
      find.descendant(
        of: find.widgetWithText(FormRow, 'Binning'),
        matching: find.byType(SkotiqDropdown),
      ),
    );

void main() {
  testWidgets('a saved binning the camera lacks is shown, and said so',
      (tester) async {
    await _pump(tester, 4);
    final dropdown = _binning(tester);
    expect(dropdown.value, '4x4');
    expect(
      find.text('This camera does not offer 4x4. Choose a binning it offers.'),
      findsOneWidget,
    );
  });

  testWidgets('an offered binning shows plainly', (tester) async {
    await _pump(tester, 2);
    final dropdown = _binning(tester);
    expect(dropdown.value, '2x2');
    expect(find.textContaining('does not offer'), findsNothing);
  });
}
