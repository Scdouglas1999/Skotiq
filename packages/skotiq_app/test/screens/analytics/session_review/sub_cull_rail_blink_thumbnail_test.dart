// Blink mode cycles the subs every 600 ms. Each frame must come from the
// memoized thumbnail, not a fresh backend request per rebuild.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/analytics/session_review/session_review_controller.dart';
import 'package:skotiq_app/screens/analytics/session_review/widgets/sub_cull_rail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

class _ReviewController extends Mock implements SessionReviewController {
  @override
  RemoveListener addListener(
    void Function(SessionReviewState) listener, {
    bool fireImmediately = true,
  }) {
    return () {};
  }

  @override
  CullRecommendationOffer get cullRecommendationOffer =>
      CullRecommendationOffer.none;
}

/// Counts thumbnail requests per image id.
class _CountingBackend extends Mock implements ImagingBackend {
  final Map<int, int> requests = <int, int>{};

  @override
  Future<Uint8List> getImageThumbnail(int imageId) async {
    requests[imageId] = (requests[imageId] ?? 0) + 1;
    return Uint8List(0);
  }
}

DbCapturedImage _sub(int id) => DbCapturedImage(
      id: id,
      filePath: '/tmp/light-$id.fits',
      fileName: 'light-$id.fits',
      fileFormat: 'fits',
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      capturedAt: DateTime.utc(2026, 7, 15),
      createdAt: DateTime.utc(2026, 7, 15),
      isAccepted: true,
      isPlateSolved: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('blink mode shows each sub from the thumbnail it already has',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    final backend = _CountingBackend();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [imagingBackendProvider.overrideWithValue(backend)],
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: SubCullRail(
              subs: [_sub(7), _sub(8)],
              controller: _ReviewController(),
              onTapSub: (_) {},
              onSetAccepted: (_, __) {},
              onBulkCull: ({hfrThreshold, qualityThreshold}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Blink mode'));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }

    expect(backend.requests[7], 1, reason: 'two blink passes over sub 7');
    expect(backend.requests[8], 1, reason: 'two blink passes over sub 8');

    await tester.tap(find.text('Stop blink'));
    await tester.pump();
  });
}
