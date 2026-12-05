// The inspector's text and number inputs are the app's one field, so a step
// editor's field has the same well, height and error ring as every other form.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/sequencer/widgets/node_property_widgets.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Widget _host(Widget child) => MaterialApp(
      theme: SkotiqTheme.dark,
      home: Scaffold(body: SizedBox(width: 300, child: child)),
    );

void main() {
  testWidgets('a number input is a mono SkotiqTextField at the field height',
      (tester) async {
    await tester.pumpWidget(_host(NodeNumberInput(
      colors: SkotiqColors.dark,
      value: 60,
      suffix: 's',
      onChanged: (_) {},
    )));

    final field = tester.widget<SkotiqTextField>(find.byType(SkotiqTextField));
    expect(field.mono, isTrue);
    expect(field.suffix, 's');
    // The painted well is the field height; on touch (the test platform) it
    // sits centered in the 48 px touch box.
    final well = find
        .descendant(
          of: find.byType(SkotiqTextField),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration != null,
          ),
        )
        .first;
    expect(tester.getSize(well).height, SkotiqTokens.inputHeight);
    expect(tester.getSize(find.byType(SkotiqTextField)).height,
        SkotiqTokens.minTouchTarget);
  });

  testWidgets('an out-of-range number draws the field error ring',
      (tester) async {
    await tester.pumpWidget(_host(NodeNumberInput(
      colors: SkotiqColors.dark,
      value: 5,
      min: 1,
      max: 10,
      onChanged: (_) {},
    )));

    await tester.enterText(find.byType(TextField), '50');
    await tester.pump();

    expect(tester.widget<SkotiqTextField>(find.byType(SkotiqTextField)).invalid,
        isTrue);
    expect(find.text('Range: 1–10'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
      'malformed text is flagged on the shared field, and a multi-line '
      'template keeps its variable picker', (tester) async {
    await tester.pumpWidget(_host(Column(
      children: [
        NodeTextInput(
          value: '{bad',
          maxLines: 6,
          hasError: true,
          onChanged: (_) {},
        ),
        NodeTextInput(
          value: '',
          maxLines: 4,
          variables: interpolationCatalog,
          onChanged: (_) {},
        ),
      ],
    )));

    final fields = tester
        .widgetList<SkotiqTextField>(find.byType(SkotiqTextField))
        .toList();
    expect(fields, hasLength(2));
    expect(fields.first.invalid, isTrue);
    expect(fields.last.invalid, isFalse);
    expect(
      find.descendant(
        of: find.byType(SkotiqTextField).last,
        matching: find.byType(SkotiqIconButton),
      ),
      findsOneWidget,
    );
  });
}
