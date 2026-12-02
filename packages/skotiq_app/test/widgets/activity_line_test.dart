import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/widgets/activity_line.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  test('durations read as seconds, then minutes and seconds', () {
    expect(formatActivityDuration(const Duration(seconds: 7)), '7 s');
    expect(formatActivityDuration(const Duration(seconds: 65)), '1 min 05 s');
    expect(formatActivityDuration(const Duration(seconds: -2)), '0 s');
  });

  testWidgets(
      'the timer counts from when the stage began, and restarts with '
      'a new stage', (tester) async {
    var now = DateTime.utc(2026, 12, 2, 22);
    Widget line(String label) => MaterialApp(
          theme: SkotiqTheme.dark,
          home: Scaffold(
            body: StageTimerLine(label: label, now: () => now),
          ),
        );

    await tester.pumpWidget(line('Exposing'));
    expect(find.text('0 s'), findsOneWidget);

    now = now.add(const Duration(seconds: 12));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('12 s'), findsOneWidget);

    await tester.pumpWidget(line('Solving'));
    expect(find.text('Solving'), findsOneWidget);
    expect(find.text('0 s'), findsOneWidget);
  });
}
