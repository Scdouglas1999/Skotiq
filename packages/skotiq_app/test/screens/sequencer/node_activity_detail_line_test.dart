// The Activity tab of an exposure step shows the step's line only when it is
// not the line of the frame report the grid already shows: an error written
// after frames must reach the operator, a frame line must not repeat the
// grid, and both hold after the run clears its per-node maps.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/node_activity_tab.dart';
import 'package:skotiq_bridge/events.dart'
    show InstructionProgressDetail_Exposure;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

const _frameLine = 'Frame 2/4 (60.0s)';
const _error = 'Error: the camera stopped responding';

Future<RunRecordNotifier> _pumpTab(
    WidgetTester tester, ExposureNode node) async {
  final handle = await pumpAppScreen(
    tester,
    SizedBox(
      width: 400,
      height: 800,
      child: NodeActivityTab(colors: SkotiqColors.dark, node: node),
    ),
    size: const Size(420, 900),
  );
  final run = handle.container.read(runRecordProvider.notifier);
  run.updateNodeStatus(node.id, NodeStatus.running);
  run.updateNodeStructuredProgress(
    node.id,
    50,
    const InstructionProgressDetail_Exposure(
      frame: 2,
      total: 4,
      durationSecs: 60,
    ),
  );
  run.updateNodeProgress(node.id, 50, _frameLine);
  await tester.pump();
  return run;
}

void main() {
  final node = ExposureNode(filter: 'L', count: 4, durationSecs: 60);

  testWidgets('a frame report line does not repeat the grid', (tester) async {
    final run = await _pumpTab(tester, node);
    expect(find.text('2 of 4 done · capturing 3'), findsOneWidget);
    expect(find.text(_frameLine), findsNothing);

    run.resetProgress();
    await tester.pump();
    expect(find.text(_frameLine), findsNothing, reason: 'after the run');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('an error written after frames is shown', (tester) async {
    final run = await _pumpTab(tester, node);
    run.updateNodeWords(node.id, 0, _error);
    await tester.pump();
    expect(find.text(_error), findsOneWidget);
    expect(find.text('2 of 4 done · capturing 3'), findsOneWidget);

    run.resetProgress();
    await tester.pump();
    expect(find.text(_error), findsOneWidget, reason: 'after the run');
    await tester.pump(const Duration(seconds: 1));
  });
}
