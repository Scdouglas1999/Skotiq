// The Sequencer's canvas bar reaches the night's setup tools by their own
// names, and its per-sequence flat exposure tool is named and drawn so it
// cannot be taken for the flat wizard.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_app/router/app_routes.dart';
import 'package:skotiq_app/screens/sequencer/widgets/sequence_toolbar.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/pump_app_screen.dart';
import 'canvas_bar_menu.dart';

IconData? _iconOf(WidgetTester tester, String label) {
  final item = find.ancestor(
    of: canvasBarAction(label),
    matching: find.byType(PopupMenuItem<(int,)>),
  );
  final icons = find.descendant(of: item, matching: find.byType(Icon));
  return tester.widget<Icon>(icons.first).icon;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'flat exposures for a sequence and the flat wizard read as two tools',
      (tester) async {
    await pumpAppScreen(
      tester,
      Builder(
        builder: (context) => SequenceToolbar(colors: SkotiqColors.of(context)),
      ),
      size: const Size(1600, 900),
    );
    await openCanvasBarMenu(tester);

    const perSequence =
        'Set flat exposures for this sequence (create or open a sequence '
        'first)';
    expect(canvasBarAction(perSequence), findsOneWidget);
    expect(find.textContaining('Calibrate flat exposures'), findsNothing);
    expect(canvasBarAction('Take flats'), findsOneWidget);
    expect(canvasBarAction('Polar alignment'), findsOneWidget);

    expect(_iconOf(tester, perSequence), LucideIcons.calculator);
    expect(_iconOf(tester, 'Take flats'), AppRoute.flatWizard.icon);
    expect(
      _iconOf(tester, perSequence),
      isNot(_iconOf(tester, 'Take flats')),
    );
    expect(_iconOf(tester, 'Polar alignment'), AppRoute.polarAlignment.icon);
  });
}
