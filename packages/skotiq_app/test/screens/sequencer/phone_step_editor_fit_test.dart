// The step editor on a phone: the full-screen properties route upright and
// the narrow split pane on its side. The densest editors (Smart Exposure,
// Target Scheduler) lay out and scroll end to end without an overflow.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/node_properties_panel.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../golden/surface_golden_harness.dart';
import '../../harness/pump_app_screen.dart';

final _smart = SmartExposureNode(
  id: 'smart',
  name: 'Smart',
  plans: const [
    FilterPlan(
      filterName: 'L',
      durationSecs: 30,
      gain: 100,
      offset: 10,
      binning: BinningMode.one,
    ),
    FilterPlan(
      filterName: 'Ha',
      durationSecs: 180,
      gain: 200,
      offset: 20,
      binning: BinningMode.two,
    ),
  ],
);

final _scheduler = TargetSchedulerNode(id: 'scheduler', name: 'Scheduler');

Sequence _plan() {
  final root = InstructionSetNode(name: 'Root');
  final steps = [_smart, _scheduler];
  return Sequence.create(
    name: 'Plan',
    nodes: {
      for (final s in steps) s.id: s.copyWith(parentId: root.id),
      root.id: root.copyWith(childIds: [for (final s in steps) s.id]),
    },
    rootNodeId: root.id,
  );
}

void main() {
  for (final (label, size) in [
    ('upright', const Size(360, 640)),
    ('on its side', const Size(640, 360)),
  ]) {
    for (final nodeId in ['smart', 'scheduler']) {
      testWidgets('$label: the $nodeId editor fits and scrolls',
          (tester) async {
        await SurfaceGoldenHarness.ensureCaptureFonts();
        final notifier = CurrentSequenceNotifier();
        // ignore: invalid_use_of_protected_member
        notifier.state = _plan();
        final handle = await pumpAppScreen(
          tester,
          const SequencerScreen(),
          size: size,
          settle: false,
          extraOverrides: [
            currentSequenceProvider.overrideWith((_) => notifier),
            ledgerClockProvider.overrideWith(
              (ref) => const Stream<DateTime>.empty(),
            ),
          ],
        );
        await tester.pump(const Duration(milliseconds: 600));

        handle.container.read(selectedNodeIdProvider.notifier).state = nodeId;
        await tester.pump();
        if (size.height > size.width) {
          showSequencerPropertiesSheet(
            tester.element(find.byType(SequenceTree)),
            SkotiqColors.dark,
          );
        }
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        final panel = find.byType(NodePropertiesPanel);
        expect(panel, findsOneWidget);
        expect(tester.takeException(), isNull);

        final out = Platform.environment['SKOTIQ_EDITOR_SHOT_DIR'];
        if (out != null) {
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile(
              Uri.file('$out/${nodeId}_${size.width.toInt()}.png').toString(),
            ),
          );
        }

        for (var i = 0; i < 8; i++) {
          await tester.drag(panel, const Offset(0, -300));
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
        }
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }
}
