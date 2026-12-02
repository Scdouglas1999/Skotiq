// The Binning field shows the binning a capture will ask for, the same value
// Tonight shows. Only a connected camera whose list has loaded is said not to
// offer it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/capture_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

const _cameraId = 'cam-1';
const _notOffered =
    'This camera does not offer 4x4. Choose a binning it offers.';

Future<void> _pump(
  WidgetTester tester,
  int bin, {
  bool connected = true,
}) async {
  await pumpAppScreen(
    tester,
    const Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 244,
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
      if (connected) ...[
        cameraStateProvider.overrideWith((ref) {
          return CameraStateNotifier(ref)
            ..setConnecting(_cameraId, 'Test camera')
            ..setConnected();
        }),
        cameraCapabilitiesProvider(_cameraId).overrideWith(
          (ref) async => const CameraCapabilities(
            maxWidth: 4144,
            maxHeight: 2822,
            bitDepth: 16,
          ),
        ),
      ],
      cameraBinningOptionsProvider.overrideWith(
        (ref, id) => const ['1x1', '2x2'],
      ),
    ],
  );
  await tester.pump();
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
    expect(_binning(tester).value, '4x4');
    expect(find.text(_notOffered), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with no camera the saved binning shows and nothing is claimed',
      (tester) async {
    await _pump(tester, 4, connected: false);
    expect(_binning(tester).value, '4x4');
    expect(find.textContaining('does not offer'), findsNothing);
  });

  testWidgets('an offered binning shows plainly', (tester) async {
    await _pump(tester, 2);
    expect(_binning(tester).value, '2x2');
    expect(find.textContaining('does not offer'), findsNothing);
  });
}
