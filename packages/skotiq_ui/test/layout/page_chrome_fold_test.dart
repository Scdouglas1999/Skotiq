import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

const _headerKey = Key('header');
const _footKey = Key('foot');

/// A page under a [PageChromeScope]: a folding header, a list of [rows]
/// 40 px rows and a folding bar at its foot.
Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  int rows = 60,
  bool accessibleNavigation = false,
  String page = '/plan',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: size,
        accessibleNavigation: accessibleNavigation,
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: PageChromeScope(
          page: page,
          child: Column(
            children: [
              // No width of its own: the fold keeps it the page's width.
              const PageChromeFold(
                child: ColoredBox(
                  color: Color(0xFF000000),
                  child: SizedBox(key: _headerKey, height: 48),
                ),
              ),
              Expanded(
                child: ListView(
                  children: [
                    for (var i = 0; i < rows; i++)
                      SizedBox(height: 40, child: Text('row $i')),
                  ],
                ),
              ),
              const PageChromeFold(
                edge: PageChromeEdge.bottom,
                child: SizedBox(key: _footKey, height: 56),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The height the fold around [key] takes in the page.
double _foldHeight(WidgetTester tester, Key key) => tester
    .getSize(
      find.ancestor(of: find.byKey(key), matching: find.byType(ClipRect)).first,
    )
    .height;

Future<void> _drag(WidgetTester tester, double dy) async {
  await tester.drag(find.byType(ListView), Offset(0, dy));
  await tester.pumpAndSettle();
}

void main() {
  const onItsSide = Size(880, 360);

  testWidgets('a phone on its side folds the chrome while scrolling down', (
    tester,
  ) async {
    await _pump(tester, size: onItsSide);
    expect(_foldHeight(tester, _headerKey), 48);
    expect(_foldHeight(tester, _footKey), 56);

    await _drag(tester, -200);
    expect(_foldHeight(tester, _headerKey), 0);
    expect(_foldHeight(tester, _footKey), 0);
    // Folded chrome is out of reach, not only out of sight.
    expect(find.byKey(_headerKey).hitTestable(), findsNothing);

    await _drag(tester, 60);
    expect(_foldHeight(tester, _headerKey), 48);
    expect(_foldHeight(tester, _footKey), 56);
  });

  testWidgets('a slow drag of many small steps folds too', (tester) async {
    await _pump(tester, size: onItsSide);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    // Past the touch slop, then half-pixel steps.
    await gesture.moveBy(const Offset(0, -30));
    for (var i = 0; i < 200; i++) {
      await gesture.moveBy(const Offset(0, -0.5));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 0);
  });

  testWidgets('back at the top the chrome returns', (tester) async {
    await _pump(tester, size: onItsSide);
    await _drag(tester, -300);
    expect(_foldHeight(tester, _headerKey), 0);
    // A fling back to the top: the last steps are at the top.
    await tester.fling(find.byType(ListView), const Offset(0, 2000), 4000);
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('a page that only just overflows never folds', (tester) async {
    // 10 rows of 40 against about 256 px of list: under the fold's margin.
    await _pump(tester, size: onItsSide, rows: 10);
    await _drag(tester, -200);
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('portrait, a tablet and a screen reader keep the chrome', (
    tester,
  ) async {
    for (final size in const [Size(411, 900), Size(1024, 768)]) {
      await _pump(tester, size: size);
      await _drag(tester, -300);
      expect(_foldHeight(tester, _headerKey), 48, reason: '$size');
    }
    await _pump(tester, size: onItsSide, accessibleNavigation: true);
    await _drag(tester, -300);
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('turning the phone upright unfolds the chrome', (tester) async {
    await _pump(tester, size: onItsSide);
    await _drag(tester, -300);
    expect(_foldHeight(tester, _headerKey), 0);
    await _pump(tester, size: const Size(360, 880));
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('folded chrome keeps the page width', (tester) async {
    await _pump(tester, size: onItsSide);
    expect(tester.getSize(find.byKey(_headerKey)).width, onItsSide.width);
  });

  testWidgets('content that shrinks under folded chrome brings it back', (
    tester,
  ) async {
    await _pump(tester, size: onItsSide);
    await _drag(tester, -300);
    expect(_foldHeight(tester, _headerKey), 0);
    // A shorter panel replaces the long one: no scroll will ever come.
    await _pump(tester, size: onItsSide, rows: 5);
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('a new page starts unfolded', (tester) async {
    await _pump(tester, size: onItsSide);
    await _drag(tester, -300);
    expect(_foldHeight(tester, _headerKey), 0);
    await _pump(tester, size: onItsSide, page: '/equipment');
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('a page scrolling itself leaves the chrome as it is', (
    tester,
  ) async {
    await _pump(tester, size: onItsSide);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    position.jumpTo(400);
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
    // Not awaited: the test pumps the frames the animation runs on.
    unawaited(
      position.animateTo(
        800,
        duration: const Duration(milliseconds: 200),
        curve: Curves.linear,
      ),
    );
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 48);
  });

  testWidgets('a hidden list at its top does not unfold the chrome', (
    tester,
  ) async {
    tester.view.physicalSize = onItsSide;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget list(int n) => ListView(
      children: [for (var i = 0; i < n; i++) const SizedBox(height: 40)],
    );
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: onItsSide),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: PageChromeScope(
            page: '/plan',
            child: Column(
              children: [
                const PageChromeFold(
                  child: SizedBox(key: _headerKey, height: 48),
                ),
                // Like Plan's tabs: every list laid out, one shown.
                Expanded(child: IndexedStack(children: [list(60), list(60)])),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.drag(find.byType(ListView).first, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(_foldHeight(tester, _headerKey), 0);
  });
}
