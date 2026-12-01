import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: SkotiqTheme.dark,
      home: Scaffold(
        body: Center(child: SizedBox(width: 240, child: child)),
      ),
    ),
  );

  testWidgets('the face runs the default action, the chevron the menu', (
    tester,
  ) async {
    var pressed = 0;
    final picked = <String>[];
    await pump(
      tester,
      SkotiqSplitButton<String>(
        label: 'Slew',
        menuTooltip: 'More slew options',
        onPressed: () => pressed++,
        entries: const <SkotiqMenuEntry<String>>[
          SkotiqMenuChoice('slew', 'Slew'),
          SkotiqMenuChoice(
            'center',
            'Slew & center',
            enabled: false,
            subtitle: 'Needs a plate solver',
          ),
        ],
        onSelected: picked.add,
      ),
    );

    await tester.tap(find.text('Slew'));
    expect(pressed, 1);

    await tester.tap(find.bySemanticsLabel('More slew options'));
    await tester.pumpAndSettle();
    expect(find.text('Needs a plate solver'), findsOneWidget);

    await tester.tap(find.text('Slew & center'));
    await tester.pumpAndSettle();
    expect(picked, isEmpty, reason: 'a disabled row takes no pick');
    expect(find.text('Needs a plate solver'), findsOneWidget);

    await tester.tap(find.text('Slew').last);
    await tester.pumpAndSettle();
    expect(picked, <String>['slew']);
    expect(pressed, 1);
  });

  testWidgets('without callbacks both halves are disabled', (tester) async {
    await pump(
      tester,
      const SkotiqSplitButton<String>(
        label: 'Slew',
        menuTooltip: 'More slew options',
        entries: <SkotiqMenuEntry<String>>[SkotiqMenuChoice('slew', 'Slew')],
        onSelected: null,
      ),
    );
    final buttons = tester.widgetList<SkotiqButton>(find.byType(SkotiqButton));
    expect(buttons, hasLength(2));
    expect(buttons.every((b) => b.onPressed == null), isTrue);
  });

  testWidgets('a menu button without a callback is disabled', (tester) async {
    await pump(
      tester,
      const SkotiqMenuButton<int>(
        tooltip: 'More',
        entries: <SkotiqMenuEntry<int>>[SkotiqMenuChoice(1, 'One')],
        onSelected: null,
      ),
    );
    expect(
      tester.widget<SkotiqIconButton>(find.byType(SkotiqIconButton)).onPressed,
      isNull,
    );
  });
}
