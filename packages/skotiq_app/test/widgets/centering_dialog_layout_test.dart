import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/widgets/centering_dialog.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../harness/harness.dart';

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

class _Solver extends PlateSolveService {
  _Solver(Ref ref)
      : super(plateSolveReadersOf(ref), host: ref.providerBackendScope());
  @override
  Future<void> ensureSolverAvailable() async {}
}

class _Centering extends CenteringService {
  _Centering(Ref ref) : super(centeringReadersOf(ref));
  final result = Completer<CenteringResult>();

  @override
  Future<CenteringResult> centerOnTarget({
    required double targetRa,
    required double targetDec,
    CenteringConfig config = const CenteringConfig(),
    void Function(CenteringStatus)? onStatusUpdate,
  }) =>
      result.future;

  @override
  Future<void> stop() async {}
}

CapturedImageData _frame() => CapturedImageData(
      width: 2,
      height: 2,
      displayData: Uint8List(16),
      histogram: List<int>.filled(256, 0),
      stats: const ImageStats(mean: 100, stdDev: 5, hfr: 1.5),
      capturedAt: DateTime.utc(2026, 7, 15),
      settings: const ExposureSettings(exposureTime: 1, gain: 100, offset: 10),
      filePath: '/tmp/frame.fits',
    );

class _Page extends StatelessWidget {
  const _Page();
  @override
  Widget build(BuildContext context) => Scaffold(
        body: TextButton(
          onPressed: () => showCenteringDialog(
              context: context,
              targetRa: 22.78,
              targetDec: 58.1,
              targetName: 'NGC7380'),
          child: const Text('Open centering'),
        ),
      );
}

void main() {
  /// Whether the running dialog shows the frame beside its status column
  /// rather than at the top of it.
  Future<bool> frameBesideStatus(WidgetTester tester, Size size) async {
    late _Centering service;
    await pumpAppScreen(tester, const _Page(), size: size, extraOverrides: [
      activeEquipmentProfileProvider.overrideWithValue(null),
      appSettingsProvider.overrideWith(_Settings.new),
      plateSolveServiceProvider.overrideWith(_Solver.new),
      centeringServiceProvider.overrideWith((ref) => service = _Centering(ref)),
      currentImageProvider.overrideWith((ref) => _frame()),
    ]);
    await tester.tap(find.text('Open centering'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start centering'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final dialog = find.byType(CenteringDialog);
    final frame =
        find.descendant(of: dialog, matching: find.byType(AspectRatio));
    expect(frame, findsOneWidget);
    final inColumn = find.descendant(
      of: find.descendant(
          of: dialog, matching: find.byType(SingleChildScrollView)),
      matching: find.byType(AspectRatio),
    );
    final beside = inColumn.evaluate().isEmpty;
    service.result.complete(CenteringResult.failure(
        errorMessage: 'done', iterations: 1, iterationHistory: const []));
    await tester.pump();
    return beside;
  }

  testWidgets('a narrow window stacks the frame above the status',
      (tester) async {
    expect(
      await frameBesideStatus(
          tester, const Size(SkotiqTokens.breakpointTablet - 4, 900)),
      isFalse,
    );
  });

  testWidgets('a window at the tablet breakpoint puts the frame beside it',
      (tester) async {
    expect(
      await frameBesideStatus(
          tester, const Size(SkotiqTokens.breakpointTablet, 900)),
      isTrue,
    );
  });
}
