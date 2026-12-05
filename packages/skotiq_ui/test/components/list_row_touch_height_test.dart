import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<double> _rowHeight(
  WidgetTester tester,
  TargetPlatform platform, {
  VoidCallback? onTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: SkotiqTheme.dark.copyWith(platform: platform),
      home: Scaffold(
        body: Column(
          children: [ListRow(title: 'Plan', onTap: onTap)],
        ),
      ),
    ),
  );
  return tester.getSize(find.byType(ListRow)).height;
}

void main() {
  testWidgets('a tappable row is a touch target on a touch platform', (
    tester,
  ) async {
    expect(
      await _rowHeight(tester, TargetPlatform.android, onTap: () {}),
      greaterThanOrEqualTo(SkotiqTokens.minTouchTarget),
    );
    var taps = 0;
    await _rowHeight(tester, TargetPlatform.android, onTap: () => taps++);
    final rect = tester.getRect(find.byType(ListRow));
    // Near the top edge, outside the text line: still the row's tap.
    await tester.tapAt(Offset(rect.center.dx, rect.top + 4));
    expect(taps, 1);
  });

  testWidgets('desktop and untappable rows keep their density', (tester) async {
    final desktop = await _rowHeight(
      tester,
      TargetPlatform.linux,
      onTap: () {},
    );
    expect(desktop, lessThan(SkotiqTokens.minTouchTarget));
    expect(await _rowHeight(tester, TargetPlatform.android), desktop);
  });
}
