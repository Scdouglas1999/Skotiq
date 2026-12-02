// A master the imaging computer holds can be saved to this computer from the
// library, with its progress and any failure shown in place.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/darkroom/calibration/calibration_library_panel.dart';
import 'package:skotiq_app/services/path_picker_port.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/fake_path_picker.dart';
import '../../../harness/harness.dart';

final _master = CalibrationMasterRecord(
  type: CalibrationMasterType.dark,
  id: 7,
  filePath: r'C:\Skotiq\masters\dark_300s_g100.fits',
  isMaster: true,
  frameCount: 30,
  exposureSeconds: 300,
  gain: 100,
  createdAt: DateTime.now(),
);

class _HostLibrary extends Fake implements CalibrationLibrary {
  _HostLibrary({required this.onHost});

  /// Whether the masters' files are on another machine.
  final bool onHost;
  final saved = <String>[];
  Completer<void>? transfer;
  void Function(double)? progress;

  @override
  Future<List<CalibrationMasterRecord>> listMasters({
    CalibrationLibraryFilter filter = const CalibrationLibraryFilter(),
    bool enrichFromHeaders = true,
  }) async =>
      [_master];

  @override
  HostFileDownload? masterFileDownload(CalibrationMasterRecord record) =>
      !onHost
          ? null
          : (path, {onProgress}) async {
              saved.add(path);
              progress = onProgress;
              transfer = Completer<void>();
              await transfer!.future;
            };
}

Future<void> _pump(WidgetTester tester, _HostLibrary library) async {
  await pumpAppScreen(
    tester,
    const SingleChildScrollView(child: CalibrationLibraryPanel()),
    size: const Size(1000, 700),
    settle: false,
    extraOverrides: [
      calibrationLibraryProvider.overrideWithValue(library),
      pathPickerProvider.overrideWithValue(
        FakePathPicker.exportTo('/home/me/dark_300s_g100.fits'),
      ),
    ],
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder _downloadButton() => find.byWidgetPredicate(
      (w) => w is SkotiqIconButton && w.tooltip == 'Download to this computer',
    );

void main() {
  testWidgets('a host master downloads where the operator chooses',
      (tester) async {
    final library = _HostLibrary(onHost: true);
    await _pump(tester, library);

    await tester.tap(_downloadButton());
    await tester.pump();
    expect(library.saved, ['/home/me/dark_300s_g100.fits']);

    library.progress!(0.42);
    await tester.pump();
    expect(find.text('42%'), findsOneWidget);
    expect(_downloadButton(), findsNothing);

    library.transfer!.completeError(StateError('host went away'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Download failed'), findsOneWidget);
    expect(_downloadButton(), findsOneWidget);
  });

  testWidgets('a master on this computer offers no download', (tester) async {
    await _pump(tester, _HostLibrary(onHost: false));
    expect(find.text('Dark'), findsWidgets);
    expect(_downloadButton(), findsNothing);
  });
}
