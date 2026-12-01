// Every menu trigger keeps rendering, and keeps opening its menu, inside the
// parents that measure their children first: a min-size row, an
// IntrinsicWidth bar, an IntrinsicHeight row and a wrap.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

const _entries = <SkotiqMenuEntry<String>>[
  SkotiqMenuChoice('a', 'Alpha'),
  SkotiqMenuChoice('b', 'Beta', checked: true),
];

typedef _Trigger = Widget Function(ValueChanged<String> onPicked);

final Map<String, _Trigger> _triggers = {
  'menu button': (onPicked) => SkotiqMenuButton<String>(
    tooltip: 'More actions',
    entries: _entries,
    onSelected: onPicked,
  ),
  'labelled button': (onPicked) => Builder(
    builder: (anchor) => SkotiqButton(
      label: 'Overlays',
      size: ButtonSize.small,
      variant: ButtonVariant.ghost,
      onPressed: () async {
        final picked = await showSkotiqMenu<String>(anchor, _entries);
        if (picked != null) onPicked(picked.$1);
      },
    ),
  ),
  'menu chip': (onPicked) => SkotiqMenuChip<String>(
    label: 'Speed: 1x',
    entries: _entries,
    onSelected: onPicked,
  ),
};

final Map<String, Widget Function(Widget trigger)> _parents = {
  'Row(min)': (trigger) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [const Text('Label'), trigger],
  ),
  'IntrinsicWidth': (trigger) =>
      IntrinsicWidth(child: Row(children: [const Text('Label'), trigger])),
  'IntrinsicHeight': (trigger) =>
      IntrinsicHeight(child: Row(children: [const Text('Label'), trigger])),
  'Wrap': (trigger) => Wrap(children: [const Text('Label'), trigger]),
};

void main() {
  for (final trigger in _triggers.entries) {
    for (final parent in _parents.entries) {
      testWidgets('a ${trigger.key} in ${parent.key} renders and opens', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(800, 600);
        addTearDown(tester.view.reset);
        String? picked;
        await tester.pumpWidget(
          MaterialApp(
            theme: SkotiqTheme.dark,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: parent.value(trigger.value((v) => picked = v)),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);

        final face = find.descendant(
          of: find.byWidgetPredicate(
            (w) =>
                w is SkotiqMenuButton ||
                w is SkotiqButton ||
                w is SkotiqMenuChip,
          ),
          matching: find.byType(GestureDetector),
        );
        final size = tester.getSize(face.first);
        expect(size.width, greaterThan(0));
        expect(size.height, greaterThan(0));

        await tester.tap(face.first);
        await tester.pumpAndSettle();
        expect(find.text('Alpha'), findsOneWidget);
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
        expect(picked, 'a');
      });
    }
  }
}
