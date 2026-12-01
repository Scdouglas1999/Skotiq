import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

Future<BuildContext> _pump(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 600);
  addTearDown(tester.view.reset);
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      // SkotiqTheme.dark is built once, on the platform of the first test that
      // reads it; each test here asks for its own variant.
      theme: SkotiqTheme.dark.copyWith(platform: defaultTargetPlatform),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.expand();
          },
        ),
      ),
    ),
  );
  return captured;
}

const _entries = <SkotiqMenuEntry<String>>[
  SkotiqMenuChoice('up', 'Move up', icon: LucideIcons.arrowUp),
  SkotiqMenuChoice(
    'down',
    'Move down',
    enabled: false,
    tooltip: 'Already the last node in its container.',
  ),
  SkotiqMenuDivider(),
  SkotiqMenuChoice('delete', 'Delete', destructive: true),
];

void main() {
  testWidgets('a pointer menu opens at the point and reports the pick', (
    tester,
  ) async {
    final context = await _pump(tester);
    final result = showSkotiqMenuAt<String>(
      context,
      const Offset(300, 200),
      _entries,
    );
    await tester.pumpAndSettle();

    final first = tester.getRect(find.text('Move up'));
    expect(first.top, greaterThanOrEqualTo(200));
    expect(first.left, greaterThanOrEqualTo(300));

    await tester.tap(find.text('Move up'));
    await tester.pumpAndSettle();
    expect(await result, ('up',));
  });

  testWidgets('a rect menu opens against the rect and reports the pick', (
    tester,
  ) async {
    final context = await _pump(tester);
    final result = showSkotiqMenuAtRect<String>(
      context,
      const Rect.fromLTWH(400, 120, 200, 0),
      _entries,
    );
    await tester.pumpAndSettle();

    final first = tester.getRect(find.text('Move up'));
    expect(first.top, greaterThanOrEqualTo(120));
    expect(first.left, greaterThanOrEqualTo(400));

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(await result, ('delete',));
  });

  testWidgets('a disabled row takes no pick and says why on hover', (
    tester,
  ) async {
    final context = await _pump(tester);
    final result = showSkotiqMenuAt<String>(
      context,
      const Offset(100, 100),
      _entries,
    );
    await tester.pumpAndSettle();

    expect(
      find.byTooltip('Already the last node in its container.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Move down'));
    await tester.pumpAndSettle();
    expect(find.text('Move up'), findsOneWidget, reason: 'menu still open');

    await tester.tapAt(const Offset(790, 590));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });

  testWidgets('a disabled row carries its reason in its name', (tester) async {
    final handle = tester.ensureSemantics();
    final context = await _pump(tester);
    unawaited(
      showSkotiqMenuAt<String>(context, const Offset(100, 100), _entries),
    );
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel(
        'Move down: Already the last node in its container.',
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('a destructive row is painted in the error color', (
    tester,
  ) async {
    final context = await _pump(tester);
    unawaited(
      showSkotiqMenuAt<String>(context, const Offset(100, 100), _entries),
    );
    await tester.pumpAndSettle();
    final text = tester.widget<Text>(find.text('Delete'));
    expect(text.style?.color, SkotiqColors.dark.error);
  });

  testWidgets(
    'menu rows are the menu row height on a pointer platform',
    (tester) async {
      final context = await _pump(tester);
      unawaited(
        showSkotiqMenuAt<String>(context, const Offset(100, 100), _entries),
      );
      await tester.pumpAndSettle();
      for (final item in tester.widgetList<PopupMenuItem<(String,)>>(
        find.byType(PopupMenuItem<(String,)>),
      )) {
        expect(item.height, SkotiqTokens.menuRowHeight);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'menu rows are the touch minimum on a touch platform',
    (tester) async {
      final context = await _pump(tester);
      unawaited(
        showSkotiqMenuAt<String>(context, const Offset(100, 100), _entries),
      );
      await tester.pumpAndSettle();
      for (final item in tester.widgetList<PopupMenuItem<(String,)>>(
        find.byType(PopupMenuItem<(String,)>),
      )) {
        expect(item.height, SkotiqTokens.minTouchTarget);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a row with a subtitle keeps space between its lines and the next row',
    (tester) async {
      final context = await _pump(tester);
      unawaited(
        showSkotiqMenuAt<String>(context, const Offset(100, 100), const [
          SkotiqMenuChoice('a', 'Stereographic', subtitle: 'Conformal'),
          SkotiqMenuChoice('b', 'Orthographic', subtitle: 'Perspective'),
        ]),
      );
      await tester.pumpAndSettle();
      final firstSubtitle = tester.getRect(find.text('Conformal'));
      final secondLabel = tester.getRect(find.text('Orthographic'));
      expect(
        secondLabel.top - firstSubtitle.bottom,
        greaterThanOrEqualTo(2 * SkotiqTokens.spaceXs),
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
