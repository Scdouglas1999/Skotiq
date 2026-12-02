// The night's Frames view lists the session's rejections by likely cause.

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/analytics/analytics_providers.dart';
import 'package:skotiq_app/screens/analytics/history/night_entry.dart';
import 'package:skotiq_app/screens/analytics/history/night_views/frames_view.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../harness/mock_database.dart' show inMemoryDatabaseOverride;

final _session = ImagingSession(
  id: 7,
  name: 'Night: M31',
  startTime: DateTime.utc(2026, 11, 14, 21),
  totalExposures: 2,
  successfulExposures: 1,
  failedExposures: 1,
  totalIntegrationSecs: 60,
  autofocusCount: 0,
  status: 'completed',
);

DbCapturedImage _frame(int id) => DbCapturedImage(
      id: id,
      filePath: '/tmp/$id.fits',
      fileName: '$id.fits',
      fileFormat: 'fits',
      frameType: 'light',
      exposureDuration: 30,
      binX: 1,
      binY: 1,
      capturedAt: DateTime.utc(2026, 11, 14, 22),
      createdAt: DateTime.utc(2026, 11, 14, 22),
      isAccepted: id == 1,
      isPlateSolved: false,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Frames view shows the night\'s rejections by cause',
      (tester) async {
    final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    final service = ForensicsService(db);
    addTearDown(() async {
      await service.dispose();
      await db.close();
    });
    await service.recordRejection(
      sessionId: '7',
      frameIndex: 2,
      totalFrames: 2,
      rejectPath: '/captures/Reject/m31_L_0002.fits',
      reason: 'star count 15 below minimum 80',
      causeLabel: LikelyCause.cloudPassage.label,
      evidence: const ['Sky brightness dropped 0.70 mag in last 60s'],
      environment: const ForensicEnvironment(skyBrightnessMag: 20.5),
    );

    final container = ProviderContainer(overrides: [
      inMemoryDatabaseOverride(),
      forensicsServiceProvider.overrideWithValue(service),
      dbSessionImagesProvider(7)
          .overrideWith((ref) => Stream.value([_frame(1), _frame(2)])),
    ]);
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: NightFramesView(
            entry: NightEntry(session: _session),
            padding: const EdgeInsets.all(16),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('WHY DID THIS FRAME FAIL?'), findsOneWidget);
    expect(find.text('1 rejection'), findsOneWidget);
  });
}
