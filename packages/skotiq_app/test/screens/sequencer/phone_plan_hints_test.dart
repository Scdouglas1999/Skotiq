// What the phone Sequencer tells the operator to do next. A phone has no "+"
// and no palette to drag from: it adds with the "Add a step" and "Add a
// target" buttons, so the hints name those.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

Sequence _plan() {
  final root = InstructionSetNode(name: 'Root');
  final step = ExposureNode(name: 'Lum', durationSecs: 120, count: 20);
  return Sequence.create(
    name: 'Plan',
    nodes: {
      step.id: step.copyWith(parentId: root.id),
      root.id: root.copyWith(childIds: [step.id]),
    },
    rootNodeId: root.id,
  );
}

void main() {
  testWidgets('an empty plan on an upright phone names its real buttons',
      (tester) async {
    await pumpAppScreen(
      tester,
      const SequenceTree(colors: SkotiqColors.dark),
      size: const Size(390, 844),
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Build your sequence'), findsOneWidget);
    expect(find.text('Start from a target, or add any step.'), findsOneWidget);
    expect(find.textContaining('Tap +'), findsNothing);
    expect(find.text('Add a target'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a plan on an upright phone ends on the add hint',
      (tester) async {
    final notifier = CurrentSequenceNotifier();
    // ignore: invalid_use_of_protected_member
    notifier.state = _plan();
    await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: const Size(390, 844),
      settle: false,
      extraOverrides: [
        currentSequenceProvider.overrideWith((_) => notifier),
        ledgerClockProvider.overrideWith(
          (ref) => const Stream<DateTime>.empty(),
        ),
      ],
    );
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('Add a step with the button below'), findsOneWidget);
    expect(find.textContaining('Tap +'), findsNothing);
    expect(find.widgetWithText(SkotiqButton, 'Add a step'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });
}
