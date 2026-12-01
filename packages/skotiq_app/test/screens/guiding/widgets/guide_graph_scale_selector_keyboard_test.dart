// The guide graph's Time / Scale pills take keyboard focus and open their
// menu on Enter, and the picked span reaches the graph's owner.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/guiding/widgets/guide_graph_advanced.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  testWidgets('Tab reaches the Time pill and Enter opens its spans', (
    tester,
  ) async {
    Object? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 320,
            child: GuideGraphAdvanced(
              data: const [],
              now: DateTime(2026, 11, 15, 23),
              onTimeScaleChanged: (value) => picked = value,
              onYScaleChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pill = find.text('5m');
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      if (Focus.of(tester.element(pill)).hasFocus) break;
    }
    expect(Focus.of(tester.element(pill)).hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('15m'), findsOneWidget);

    await tester.tap(find.text('15m'));
    await tester.pumpAndSettle();
    expect(picked, isNotNull);
  });
}
