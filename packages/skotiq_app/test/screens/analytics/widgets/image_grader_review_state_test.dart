// The Image Grader's preview is the sequencer's answer, which arrives later
// (and over the link on a phone). Until it has answered for the rules on
// screen, or when it cannot answer, nothing can be rejected.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart' show Fake;
import 'package:skotiq_app/screens/analytics/widgets/image_grader_dialog.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart'
    show ApiReviewLimits, ApiReviewedFrame;
import 'package:skotiq_core/backend.dart' show FrameReview;
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../harness/mock_database.dart' show inMemoryDatabaseOverride;

class _UnreadableRules extends ScienceSettingsNotifier {
  @override
  Future<ScienceSettings> build() async => throw StateError('settings db');
}

class _UnreadableProducts extends Fake implements ScienceProducts {
  @override
  Future<List<PsfFieldTileRow>> getPsfTilesForSession(int sessionId) async =>
      throw StateError('science db');
}

class _HfrRule extends ScienceSettingsNotifier {
  @override
  Future<ScienceSettings> build() async => ScienceSettings(
        frameGradeRulesJson: const FrameGradeRules(maxHfr: 2).toJsonString(),
      );
}

/// A review the test answers by hand.
class _HeldReview implements FrameReview {
  final pending = <Completer<Map<int, String>>>[];

  @override
  Future<Map<int, String>> reviewFrames({
    required ApiReviewLimits limits,
    required Map<int, ApiReviewedFrame> frames,
  }) {
    final answer = Completer<Map<int, String>>();
    pending.add(answer);
    return answer.future;
  }
}

DbCapturedImage _frame(int id) => DbCapturedImage(
      id: id,
      filePath: '/data/m13_$id.fits',
      fileName: 'm13_$id.fits',
      fileFormat: 'fits',
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      capturedAt: DateTime.utc(2026, 8, 1, 5, id),
      createdAt: DateTime.utc(2026, 8, 1, 5, id),
      isAccepted: true,
      isPlateSolved: false,
      hfr: 3.5,
    );

Future<void> _open(
  WidgetTester tester,
  FrameReview review, {
  List<Override> extra = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        inMemoryDatabaseOverride(),
        scienceSettingsProvider.overrideWith(_HfrRule.new),
        frameReviewProvider.overrideWithValue(review),
        ...extra,
      ],
      child: MaterialApp(
        theme: SkotiqTheme.dark,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => ImageGraderDialog.show(
                context,
                frames: [_frame(3)],
                sessionId: 42,
              ),
              child: const Text('Open grader'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open grader'));
  await tester.pumpAndSettle();
}

SkotiqButton _rejectButton(WidgetTester tester) => tester
    .widgetList<SkotiqButton>(find.byType(SkotiqButton))
    .singleWhere((b) => b.label != 'Cancel' && b.label != 'Retry');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .physicalSize = const Size(1200, 900);
    TestWidgetsFlutterBinding
        .instance.platformDispatcher.views.first.devicePixelRatio = 1;
  });

  tearDown(() {
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .resetPhysicalSize();
    TestWidgetsFlutterBinding.instance.platformDispatcher.views.first
        .resetDevicePixelRatio();
  });

  testWidgets('nothing can be rejected until the grader answers',
      (tester) async {
    final review = _HeldReview();
    await _open(tester, review);

    expect(review.pending, isNotEmpty);
    expect(_rejectButton(tester).label, 'Reviewing frames…');
    expect(_rejectButton(tester).onPressed, isNull);
    expect(find.text('m13_3.fits'), findsNothing);

    review.pending.last.complete({3: 'Auto-grade: HFR 3.50 > 2.00'});
    await tester.pumpAndSettle();

    expect(_rejectButton(tester).label, 'Reject 1 frame');
    expect(_rejectButton(tester).onPressed, isNotNull);
    expect(find.text('m13_3.fits'), findsOneWidget);
    expect(find.text('Auto-grade: HFR 3.50 > 2.00'), findsOneWidget);
  });

  testWidgets('a review that fails says so and rejects nothing',
      (tester) async {
    final review = _HeldReview();
    await _open(tester, review);

    for (final answer in review.pending) {
      answer.completeError(StateError('the host did not answer'));
    }
    await tester.pumpAndSettle();

    expect(find.textContaining('could not be reviewed'), findsOneWidget);
    expect(_rejectButton(tester).onPressed, isNull);
    expect(_rejectButton(tester).label, 'Review failed');

    final asked = review.pending.length;
    // Retry beside an error is secondary.
    expect(
      tester
          .widget<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Retry').last)
          .variant,
      ButtonVariant.secondary,
    );
    await tester.tap(find.text('Retry').last);
    await tester.pumpAndSettle();
    expect(review.pending.length, asked + 1);
    review.pending.last.complete({3: 'Auto-grade: HFR 3.50 > 2.00'});
    await tester.pumpAndSettle();
    expect(_rejectButton(tester).label, 'Reject 1 frame');
  });

  testWidgets('an answer for rules no longer on screen is dropped',
      (tester) async {
    final review = _HeldReview();
    await _open(tester, review);
    // The saved rules load and ask; the PSF metrics load and ask again.
    expect(review.pending, hasLength(2));
    final [stale, latest] = review.pending;
    latest.complete(const {});
    await tester.pumpAndSettle();
    stale.complete({3: 'stale'});
    await tester.pumpAndSettle();

    expect(find.text('stale'), findsNothing);
    expect(_rejectButton(tester).label, 'Nothing to reject');
  });

  testWidgets('unreadable rules and measurements offer a secondary Retry each',
      (tester) async {
    await _open(
      tester,
      _HeldReview(),
      extra: [
        scienceSettingsProvider.overrideWith(_UnreadableRules.new),
        scienceProductsProvider.overrideWithValue(_UnreadableProducts()),
      ],
    );

    expect(find.textContaining('Saved grading rules could not be loaded'),
        findsOneWidget);
    expect(find.textContaining('FWHM and eccentricity are unavailable'),
        findsOneWidget);
    final retries = tester
        .widgetList<SkotiqButton>(find.widgetWithText(SkotiqButton, 'Retry'))
        .toList();
    expect(retries, hasLength(2));
    // Retry beside an error is secondary.
    for (final retry in retries) {
      expect(retry.variant, ButtonVariant.secondary);
    }
  });
}
