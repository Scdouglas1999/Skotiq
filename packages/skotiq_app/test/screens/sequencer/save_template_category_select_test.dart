// Both "save as template" dialogs pick the category with a plain select: the
// select's own field, with no bordered box drawn around it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/save_selection_template_dialog.dart';
import 'package:skotiq_app/screens/sequencer/widgets/template_details_fields.dart';
import 'package:skotiq_app/screens/sequencer/widgets/snippet_palette.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';
import '../../harness/select_frame.dart';

({Sequence sequence, ExposureNode exposure}) _sequence() {
  final exposure = ExposureNode(name: 'Lum', durationSecs: 120, count: 10);
  final root = InstructionSetNode(name: 'Sequence', childIds: [exposure.id]);
  return (
    sequence: Sequence.create(
      name: 'Night',
      nodes: {root.id: root, exposure.id: exposure},
      rootNodeId: root.id,
    ),
    exposure: exposure,
  );
}

void main() {
  testWidgets('the tree row kebab dialog: the category is one field',
      (tester) async {
    final seeded = _sequence();
    final notifier = CurrentSequenceNotifier();
    // ignore: invalid_use_of_protected_member
    notifier.state = seeded.sequence;
    await pumpAppScreen(
      tester,
      Consumer(
        builder: (context, ref, _) => SkotiqButton(
          label: 'Open',
          onPressed: () => showSaveSelectionAsTemplateDialog(
            context,
            ref,
            seeded.exposure,
          ),
        ),
      ),
      settle: false,
      extraOverrides: [currentSequenceProvider.overrideWith((_) => notifier)],
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expectSelectHasOneFrame(tester, find.byType(SkotiqDropdown));
    expectTheOneDialog(tester, name: 'Lum');
  });

  testWidgets('the snippet palette dialog: the category is one field',
      (tester) async {
    final seeded = _sequence();
    final notifier = CurrentSequenceNotifier();
    // ignore: invalid_use_of_protected_member
    notifier.state = seeded.sequence;
    await pumpAppScreen(
      tester,
      Builder(
        builder: (context) => SizedBox(
          width: 420,
          height: 900,
          child: SnippetPalette(colors: SkotiqColors.of(context)),
        ),
      ),
      size: const Size(1200, 1000),
      settle: false,
      extraOverrides: [
        currentSequenceProvider.overrideWith((_) => notifier),
        selectedNodeIdProvider.overrideWith((_) => seeded.exposure.id),
      ],
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byTooltip('Create a reusable snippet from the selected node'),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expectSelectHasOneFrame(tester, find.byType(SkotiqDropdown));
    expectTheOneDialog(tester, name: 'Lum');
  });
}

/// Both entry points open the one dialog: the same fields, the category's
/// palette name, an icon choice, and the step's name to start from.
void expectTheOneDialog(WidgetTester tester, {required String name}) {
  expect(find.text('Save as template'), findsOneWidget);
  expect(find.byType(TemplateDetailsFields), findsOneWidget);
  expect(find.text('Icon'), findsOneWidget);
  expect(find.bySemanticsLabel('puzzle icon'), findsOneWidget);
  expect(find.text(snippetCategoryLabel(SnippetCategory.custom)), findsWidgets);
  final field = tester.widget<TextField>(
    find.descendant(
      of: find.byKey(const ValueKey('template-name')),
      matching: find.byType(TextField),
    ),
  );
  expect(field.controller?.text, name);
}
