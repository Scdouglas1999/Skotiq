// The phone controls sheet names a capture on the linked host the way the
// capture bar does: "Snapshot (host)".
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/imaging_screen.dart';
import 'package:skotiq_app/tours/tour_target.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

Future<void> _pumpPhone(WidgetTester tester, Size size,
    {required bool linked}) async {
  await pumpAppScreen(
    tester,
    const ImagingScreen(),
    size: size,
    settle: false,
    extraOverrides: [isRemoteModeProvider.overrideWithValue(linked)],
  );
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

String _snapshotLabel(WidgetTester tester) => tester
    .widget<SkotiqButton>(find.byKey(TourTarget.imagingSnapshotButton.key))
    .label;

/// The app's text face, so a label's width is the width it has on a phone.
Future<void> _loadTextFont() async {
  final bytes =
      File('../skotiq_ui/assets/fonts/HankenGrotesk-VF.ttf').readAsBytesSync();
  await (FontLoader(SkotiqTypography.fontFamily)
        ..addFont(Future.value(ByteData.view(bytes.buffer))))
      .load();
}

void main() {
  setUpAll(_loadTextFont);

  for (final size in const [Size(360, 640), Size(390, 844)]) {
    testWidgets('a phone linked to a rig says Snapshot (host) at $size',
        (tester) async {
      await _pumpPhone(tester, size, linked: true);
      expect(_snapshotLabel(tester), 'Snapshot (host)');
      expect(tester.takeException(), isNull);
      final text = tester.renderObject<RenderParagraph>(find.descendant(
        of: find.byKey(TourTarget.imagingSnapshotButton.key),
        matching: find.text('Snapshot (host)'),
      ));
      expect(text.didExceedMaxLines, isFalse, reason: 'the label fits whole');
    });
  }

  testWidgets('the rig itself says Snapshot', (tester) async {
    await _pumpPhone(tester, const Size(390, 844), linked: false);
    expect(_snapshotLabel(tester), 'Snapshot');
  });
}
