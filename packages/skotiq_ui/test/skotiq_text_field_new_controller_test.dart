// A field handed a new controller shows and edits that controller's text.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Widget _app(Widget child) => MaterialApp(
  theme: SkotiqTheme.dark,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('a field shows the controller it is given now', (tester) async {
    final first = TextEditingController(text: 'Filter 1');
    final second = TextEditingController(text: 'L');
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(_app(SkotiqTextField(controller: first)));
    expect(find.text('Filter 1'), findsOneWidget);

    await tester.pumpWidget(_app(SkotiqTextField(controller: second)));
    expect(find.text('L'), findsOneWidget);
    expect(find.text('Filter 1'), findsNothing);

    await tester.enterText(find.byType(TextField), 'Ha');
    expect(second.text, 'Ha');
    expect(first.text, 'Filter 1');
  });

  testWidgets('a field that loses its controller keeps working on its own', (
    tester,
  ) async {
    final given = TextEditingController(text: 'R');
    addTearDown(given.dispose);
    await tester.pumpWidget(_app(SkotiqTextField(controller: given)));
    await tester.pumpWidget(_app(const SkotiqTextField(initialValue: 'G')));
    await tester.enterText(find.byType(TextField), 'B');
    expect(find.text('B'), findsOneWidget);
    expect(given.text, 'R');
  });
}
