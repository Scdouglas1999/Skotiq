import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<void> _pump(WidgetTester tester, Widget chip) => tester.pumpWidget(
  MaterialApp(
    // SkotiqTheme.dark is built once, on the platform of the first test that
    // reads it; each test here asks for its own variant.
    theme: SkotiqTheme.dark.copyWith(platform: defaultTargetPlatform),
    home: Scaffold(body: Center(child: chip)),
  ),
);

void main() {
  testWidgets(
    'the x removes the chip; the label does not',
    (tester) async {
      var removed = 0;
      await _pump(
        tester,
        SkotiqChip(label: '#galaxy', onDeleted: () => removed++),
      );

      await tester.tap(find.text('#galaxy'));
      await tester.pump();
      expect(removed, 0, reason: 'a click on the label is not a remove');

      await tester.tap(find.byIcon(LucideIcons.x));
      await tester.pump();
      expect(removed, 1);
      expect(
        tester.getSize(find.byType(SkotiqChip)).height,
        SkotiqTokens.chipHeight,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'the remove control is a named button',
    (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, SkotiqChip(label: '#galaxy', onDeleted: () {}));
      expect(
        tester.getSemantics(find.bySemanticsLabel('Remove #galaxy')),
        matchesSemantics(
          label: 'Remove #galaxy',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(find.byTooltip('Remove #galaxy'), findsOneWidget);
      handle.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'on touch the whole chip removes, at the touch minimum',
    (tester) async {
      var removed = 0;
      await _pump(
        tester,
        SkotiqChip(
          label: '#galaxy',
          deleteTooltip: 'Remove tag galaxy',
          onDeleted: () => removed++,
        ),
      );
      expect(
        tester.getSize(find.byType(SkotiqChip)).height,
        SkotiqTokens.minTouchTarget,
      );
      await tester.tap(find.text('#galaxy'));
      await tester.pump();
      expect(removed, 1);
      expect(find.bySemanticsLabel('Remove tag galaxy'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a disabled removable chip removes nothing',
    (tester) async {
      var removed = 0;
      await _pump(
        tester,
        SkotiqChip(
          label: '#galaxy',
          enabled: false,
          onDeleted: () => removed++,
        ),
      );
      await tester.tap(find.byIcon(LucideIcons.x));
      await tester.pump();
      expect(removed, 0);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
