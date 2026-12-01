// The frame-quality badge (GOOD / NEEDS REVIEW / POOR) must paint ON TOP of the
// thumbnail.
//
// Observed defect: the badge was the FIRST child of the tile's Stack, so every
// thumbnail that actually loaded (Image.memory, BoxFit.cover, infinite
// width/height) painted over it. The chip was therefore visible only on frames
// whose image FAILED to load — the summary said "Needs Review: 18" and the user
// could not see which 18. Stack children paint in list order, so this test pins
// the badge's position after the thumbnail.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/analytics/widgets/image_thumbnail_strip.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

DbCapturedImage _frame(int id, {required double hfr, required int stars}) =>
    DbCapturedImage(
      id: id,
      filePath: '/lights/l-$id.fits',
      fileName: 'l-$id.fits',
      fileFormat: 'fits',
      frameType: 'light',
      exposureDuration: 120,
      binX: 1,
      binY: 1,
      hfr: hfr,
      starCount: stars,
      capturedAt: DateTime.utc(2026, 7, 28),
      createdAt: DateTime.utc(2026, 7, 28),
      isAccepted: true,
      isPlateSolved: false,
    );

/// A night with one frame far softer, and far starrier-poor, than the rest:
/// the assessor grades it "poor", which is exactly the badge the cull
/// workflow depends on seeing.
List<DbCapturedImage> _night() => [
      _frame(11, hfr: 4.6, stars: 40),
      _frame(12, hfr: 2.3, stars: 150),
      _frame(13, hfr: 2.3, stars: 150),
    ];

/// The tile's Stack: the one holding both the thumbnail [Center] and the
/// badge row (a [Positioned] wrapping a [Row]).
Stack _tileStack(WidgetTester tester) {
  for (final stack in tester.widgetList<Stack>(find.byType(Stack))) {
    final hasCenter = stack.children.any((c) => c is Center);
    final hasBadge = stack.children.any(
      (c) => c is Positioned && c.child is Row,
    );
    if (hasCenter && hasBadge) return stack;
  }
  fail('No thumbnail tile Stack with a quality badge was built');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('quality badge is added after the thumbnail so it paints on top',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: ImageThumbnailStrip(images: _night()),
          ),
        ),
      ),
    );
    await tester.pump();

    // The summary claims a frame needs review…
    expect(find.textContaining('Needs review'), findsWidgets);

    final children = _tileStack(tester).children;
    final centerIndex = children.indexWhere((c) => c is Center);
    final badgeIndex = children.indexWhere(
      (c) => c is Positioned && c.child is Row,
    );
    expect(centerIndex, isNonNegative);
    expect(badgeIndex, isNonNegative);

    // …and the chip that says WHICH frame paints over the image, not under it.
    expect(
      badgeIndex,
      greaterThan(centerIndex),
      reason: 'the quality badge must come after the thumbnail in the Stack, '
          'otherwise a loaded thumbnail covers it',
    );
  });

  testWidgets('the verdict and HFR badges sit side by side inside the tile',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: ImageThumbnailStrip(images: _night()),
          ),
        ),
      ),
    );
    await tester.pump();

    final verdictText = find.descendant(
      of: find.byType(ListView),
      matching: find.text('Poor'),
    );
    final verdict = tester.getRect(verdictText);
    final hfr = tester.getRect(find.text('4.6 px'));
    final tile = tester.getRect(
      find.ancestor(of: verdictText, matching: find.byType(Stack)).first,
    );
    expect(verdict.overlaps(hfr), isFalse);
    expect(verdict.right, lessThan(hfr.left));
    expect(
        tile.contains(verdict.topLeft) && tile.contains(hfr.topRight), isTrue);
  });
}
