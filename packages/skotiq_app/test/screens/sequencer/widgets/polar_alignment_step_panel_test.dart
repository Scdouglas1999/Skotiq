import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/node_progress_panels.dart';
import 'package:skotiq_bridge/events.dart'
    show InstructionProgressDetail_PolarAlignment, PolarAlignActivity;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<void> _pump(
  WidgetTester tester,
  InstructionProgressDetail_PolarAlignment report,
  String text,
) async {
  await tester.pumpWidget(MaterialApp(
    theme: SkotiqTheme.dark,
    home: Scaffold(
      body: getProgressPanelForNode(
        node: PolarAlignmentNode(),
        colors: SkotiqColors.dark,
        progressPercent: 30,
        progressDetail: text,
        structuredProgressDetail: report,
      ),
    ),
  ));
}

int _ago(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch;

void main() {
  testWidgets('a polar alignment step names its point and times the exposure',
      (tester) async {
    await _pump(
      tester,
      InstructionProgressDetail_PolarAlignment(
        activity: PolarAlignActivity.exposing,
        sinceUnixMs: _ago(const Duration(seconds: 3)),
        durationSecs: 5,
        point: 2,
        iteration: 0,
      ),
      'Exposing point 2/3 (5 s)...',
    );

    expect(find.text('Exposing point 2 of 3'), findsOneWidget);
    expect(find.text('3 s of 5 s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a slew after a point names the point it goes to',
      (tester) async {
    await _pump(
      tester,
      InstructionProgressDetail_PolarAlignment(
        activity: PolarAlignActivity.slewing,
        sinceUnixMs: _ago(const Duration(seconds: 12)),
        point: 1,
        iteration: 0,
      ),
      'Slewing to point 2...',
    );

    expect(find.text('Slewing to point 2 of 3'), findsOneWidget);
    expect(find.text('12 s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the first slew goes to the pole region', (tester) async {
    await _pump(
      tester,
      InstructionProgressDetail_PolarAlignment(
        activity: PolarAlignActivity.slewing,
        sinceUnixMs: _ago(const Duration(seconds: 1)),
        point: 0,
        iteration: 0,
      ),
      'Slewing to pole region (RA 2.00h, Dec 85°)...',
    );

    expect(find.text('Slewing to the pole region'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an adjusting step names its frame', (tester) async {
    await _pump(
      tester,
      InstructionProgressDetail_PolarAlignment(
        activity: PolarAlignActivity.solving,
        sinceUnixMs: _ago(const Duration(seconds: 2)),
        point: 0,
        iteration: 4,
      ),
      'Plate solving frame 4 with ASTAP',
    );

    expect(find.text('Solving frame 4'), findsOneWidget);
    expect(find.textContaining('no frame solved'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
