// Both annotation panels' headers fit a 320 px panel on a touch platform,
// where every header action is a 48 px target: the actions take their own
// line instead of running off the edge.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/screens/imaging/widgets/annotation_panel.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

const _actions = [
  'Sort objects',
  'Re-annotate image',
  'Save annotated image',
  'Nothing to export until a frame is plate-solved and annotated',
];

Finder _action(String tooltip) => find.byWidgetPredicate(
      (w) => w is SkotiqIconButton && w.tooltip == tooltip,
      description: 'SkotiqIconButton("$tooltip")',
    );

Future<void> _expectActionsInside(WidgetTester tester, double width) async {
  expect(tester.takeException(), isNull);
  for (final tooltip in _actions) {
    final action = _action(tooltip);
    expect(action, findsOneWidget, reason: tooltip);
    final rect = tester.getRect(action);
    expect(rect.right, lessThanOrEqualTo(width), reason: tooltip);
    expect(rect.height, SkotiqTokens.minTouchTarget, reason: tooltip);
  }
}

void main() {
  testWidgets('the Annotations tab header fits 320 px', (tester) async {
    final handle = await pumpAppScreen(
      tester,
      const AnnotationTabPanel(colors: SkotiqColors.dark),
      size: const Size(320, 900),
      settle: false,
    );
    addTearDown(() async => handle.database.close());
    await tester.pump(const Duration(milliseconds: 100));

    await _expectActionsInside(tester, 320);
    expect(_action('Annotation presets'), findsOneWidget);
  });

  // The objects panel sits over the preview at its widest, 320 px.
  testWidgets('the detected objects panel header fits 320 px', (tester) async {
    final handle = await pumpAppScreen(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: AnnotationObjectsPanel(
          colors: SkotiqColors.dark,
          onObjectSelected: (_) {},
        ),
      ),
      size: const Size(1600, 900),
      settle: false,
    );
    addTearDown(() async => handle.database.close());
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.getSize(find.byType(AnnotationObjectsPanel)).width, 320);
    await _expectActionsInside(tester, 320);
    expect(_action('Close annotations'), findsOneWidget);
  });
}
