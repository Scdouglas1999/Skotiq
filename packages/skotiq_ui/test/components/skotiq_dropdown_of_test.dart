// `SkotiqDropdown.of`: the select over typed values, keyed by position.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    theme: SkotiqTheme.dark.copyWith(platform: TargetPlatform.linux),
    home: Scaffold(
      body: Center(child: SizedBox(width: 220, child: child)),
    ),
  );

  Finder rowAt(int index) =>
      find.byKey(ValueKey<String>('skotiqDropdownRow$index'));

  testWidgets('shows the label of the current value and returns the value '
      'picked, even where two options share a label', (tester) async {
    int? picked;
    await tester.pumpWidget(
      host(
        SkotiqDropdown.of<int>(
          value: 30,
          options: const [10, 20, 30],
          labelOf: (seconds) => seconds < 30 ? 'Short' : 'Long',
          onChanged: (value) => picked = value,
        ),
      ),
    );
    expect(find.text('Long'), findsOneWidget);

    await tester.tap(find.byType(SkotiqDropdown));
    await tester.pumpAndSettle();
    await tester.tap(rowAt(1));
    await tester.pumpAndSettle();
    expect(picked, 20);
  });

  testWidgets('a null option is an option, and a value not offered shows the '
      'hint', (tester) async {
    await tester.pumpWidget(
      host(
        SkotiqDropdown.of<int?>(
          value: null,
          options: const [null, 7],
          labelOf: (days) => days == null ? 'Forever' : '$days days',
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.text('Forever'), findsOneWidget);

    await tester.pumpWidget(
      host(
        SkotiqDropdown.of<int>(
          value: 99,
          options: const [1, 2],
          labelOf: (n) => '$n',
          hint: 'Pick one',
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.text('Pick one'), findsOneWidget);
  });

  testWidgets('a label sits above the control and names it; a helper sits '
      'below', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      host(
        SkotiqDropdown.of<int>(
          value: 1,
          options: const [0, 1],
          labelOf: (q) => 'QoS $q',
          onChanged: (_) {},
          label: 'Quality of service',
          helperText: 'Level 1 resends until the broker answers.',
        ),
      ),
    );

    final caption = tester.getRect(find.text('Quality of service'));
    final control = tester.getRect(find.text('QoS 1'));
    final helper = tester.getRect(
      find.text('Level 1 resends until the broker answers.'),
    );
    expect(caption.bottom, lessThanOrEqualTo(control.top));
    expect(helper.top, greaterThanOrEqualTo(control.bottom));
    expect(find.bySemanticsLabel(RegExp('Quality of service')), findsWidgets);
    semantics.dispose();
  });
}
