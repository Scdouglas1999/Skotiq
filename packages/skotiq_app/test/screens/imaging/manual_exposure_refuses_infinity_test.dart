// Every manual exposure editor refuses an exposure that is not a finite
// number of seconds, the rule Tonight's camera section has.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/capture_panel.dart';
import 'package:skotiq_app/screens/imaging/widgets/imaging_capture_bar.dart';
import 'package:skotiq_app/tours/tour_target.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

void _noop() {}

Future<void> _typeAndSubmit(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.enterText(field, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pump();
}

void main() {
  testWidgets('the Imaging panel refuses "Infinity" seconds', (tester) async {
    final handle = await pumpAppScreen(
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
    );
    await tester.pump();
    final before = handle.container.read(exposureSettingsProvider);

    final field = find.descendant(
      of: find.bySemanticsLabel('Exposure seconds'),
      matching: find.byType(EditableText),
    );
    await _typeAndSubmit(tester, field, 'Infinity');

    final after = handle.container.read(exposureSettingsProvider);
    expect(after.exposureTime, before.exposureTime);
    expect(after.exposureTime.isFinite, isTrue);
  });

  testWidgets('the capture bar refuses seconds too large to hold',
      (tester) async {
    final handle = await pumpAppScreen(
      tester,
      const Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 1100,
          child: ImagingCaptureBar(
            isLooping: false,
            isSingleCapture: false,
            isSavingCapture: false,
            isStoppingCapture: false,
            onSnapshot: _noop,
            onToggleLoop: _noop,
          ),
        ),
      ),
      size: const Size(1100, 900),
      settle: false,
      extraOverrides: const <Override>[],
    );
    await tester.pump();
    final before = handle.container.read(exposureSettingsProvider);

    final field = find.descendant(
      of: find.byKey(TourTarget.imagingExposureSlider.key),
      matching: find.byType(EditableText),
    );
    await _typeAndSubmit(tester, field, '9' * 400);

    final after = handle.container.read(exposureSettingsProvider);
    expect(after.exposureTime, before.exposureTime);
    expect(
      tester.widget<EditableText>(field).controller.text,
      before.exposureTime.toStringAsFixed(1),
    );
  });
}
