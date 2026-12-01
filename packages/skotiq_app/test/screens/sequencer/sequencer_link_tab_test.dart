// A link to the Sequencer that names a tab opens that tab, whichever tab was
// open last: the planner's "add to the plan" lands on the Builder this way.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/router/sequencer_route.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';

import '../../harness/pump_app_screen.dart';

void main() {
  testWidgets(
      'a Sequencer opened on the Builder tab shows it over the saved '
      'tab', (tester) async {
    final handle = await pumpAppScreen(
      tester,
      const SequencerScreen(initialTab: SequencerTab.builder),
      size: const Size(1800, 1000),
      extraOverrides: [
        sequencerTabProvider.overrideWith(
          (ref) => StateController<int>(SequencerTab.sequences.index),
        ),
        ledgerClockProvider
            .overrideWith((ref) => const Stream<DateTime>.empty()),
      ],
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      handle.container.read(sequencerTabProvider),
      SequencerTab.builder.index,
    );
    await tester.pump(const Duration(seconds: 1));
  });
}
