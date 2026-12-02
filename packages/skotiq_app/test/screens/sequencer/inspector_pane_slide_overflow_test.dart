// The inspector pane slides open without any frame of the slide overflowing:
// its content is laid out at its narrowest usable width and clipped, rather
// than squeezed through every width of the slide.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_tree/ledger_columns.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';

void main() {
  testWidgets('opening the inspector on an exposure never overflows',
      (tester) async {
    final exposure = ExposureNode(name: 'Lum', durationSecs: 120, count: 10);
    final root = InstructionSetNode(name: 'Root');
    final notifier = CurrentSequenceNotifier();
    // ignore: invalid_use_of_protected_member
    notifier.state = Sequence.create(
      name: 'Slide',
      rootNodeId: root.id,
      nodes: {
        exposure.id: exposure.copyWith(parentId: root.id),
        root.id: root.copyWith(childIds: [exposure.id]),
      },
    );
    await pumpAppScreen(
      tester,
      const SequencerScreen(),
      size: const Size(690, 900),
      extraOverrides: [
        currentSequenceProvider.overrideWith((_) => notifier),
        selectedNodeIdProvider.overrideWith((_) => exposure.id),
        ledgerClockProvider
            .overrideWith((ref) => const Stream<DateTime>.empty()),
      ],
    );
    await tester.pumpAndSettle();
    final toggle = find.byWidgetPredicate(
      (w) => w is SkotiqIconButton && w.tooltip == 'Show Properties',
    );
    if (toggle.evaluate().isEmpty) {
      fail('the properties pane is not collapsed at this width');
    }
    await tester.tap(toggle);
    final errors = <String>[];
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(milliseconds: 8));
      final error = tester.takeException();
      if (error != null) errors.add('frame $frame: $error');
    }
    await tester.pumpAndSettle();
    expect(errors, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
