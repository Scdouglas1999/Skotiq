// A sheet opened from a screen inside the phone shell must cover the bottom
// navigation (it opens on the root navigator, not the shell's), and it carries
// exactly one drag handle.

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/router/app_routes.dart';
import 'package:skotiq_app/screens/sequencer/sequencer_screen.dart';
import 'package:skotiq_app/screens/sequencer/widgets/node_palette.dart';
import 'package:skotiq_app/screens/shell/widgets/skotiq_bottom_navigation.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

const _phone = Size(390, 844);

List<Override> _overrides() {
  final notifier = CurrentSequenceNotifier();
  final root = InstructionSetNode(name: 'Root');
  // ignore: invalid_use_of_protected_member
  notifier.state = Sequence.create(
    name: 'Test',
    nodes: {root.id: root},
    rootNodeId: root.id,
  );
  return [currentSequenceProvider.overrideWith((_) => notifier)];
}

/// A phone shell: a ShellRoute (its own nested navigator) with the bottom
/// navigation under the screen, the way the app builds it.
Future<List<AppRoute>> _pumpShell(WidgetTester tester) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final picked = <AppRoute>[];
  final router = GoRouter(
    initialLocation: '/sequencer',
    routes: [
      ShellRoute(
        builder: (context, state, child) => Scaffold(
          body: child,
          bottomNavigationBar: SkotiqBottomNavigation(
            currentRoute: '/sequencer',
            onRouteSelected: picked.add,
          ),
        ),
        routes: [
          GoRoute(
            path: '/sequencer',
            builder: (context, state) => Center(
              child: TextButton(
                onPressed: () =>
                    showSequencerNodeSheet(context, context.skotiqColors),
                child: const Text('Open the step sheet'),
              ),
            ),
          ),
        ],
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(),
      child: MaterialApp.router(
        theme: SkotiqTheme.dark,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return picked;
}

void main() {
  testWidgets(
      'the Add a step sheet covers the bottom navigation and shows '
      'one drag handle', (tester) async {
    final picked = await _pumpShell(tester);
    final screenNavigator = Navigator.of(
      tester.element(find.text('Open the step sheet')),
    );

    await tester.tap(find.text('Open the step sheet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(NodePalette), findsOneWidget);
    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);

    // On the root navigator, not the shell's nested one.
    final sheetNavigator = Navigator.of(tester.element(sheet));
    expect(
      sheetNavigator,
      same(Navigator.of(tester.element(sheet), rootNavigator: true)),
    );
    expect(sheetNavigator, isNot(same(screenNavigator)));

    // It reaches the bottom edge, over the bar.
    final navRect = tester.getRect(find.byType(SkotiqBottomNavigation));
    final sheetRect = tester.getRect(sheet);
    expect(sheetRect.bottom, _phone.height);
    expect(sheetRect.top, lessThan(navRect.top));

    // The bar under the scrim takes no tap.
    await tester.tapAt(
      tester.getCenter(
        find.descendant(
          of: find.byType(SkotiqBottomNavigation),
          matching: find.text('Imaging'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(picked, isEmpty);

    // Exactly one handle: the sheet's own, and no hand-drawn bar inside the
    // content.
    await tester.tap(find.text('Open the step sheet'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(SkotiqSheetHandle), findsOneWidget);
    final handleBars = find
        .descendant(
            of: find.byType(BottomSheet), matching: find.byType(Container))
        .evaluate()
        .where((e) {
      final size = (e.renderObject! as RenderBox).size;
      return size.height == SkotiqTokens.sheetHandleHeight &&
          size.width <= SkotiqTokens.space4xl;
    });
    expect(handleBars, hasLength(1));
  });

  testWidgets('More sheet rows announce their name once and publish enabled', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pumpShell(tester);
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.byType(SkotiqSheetHandle), findsOneWidget);
    const planLabel = 'Plan';
    expect(find.bySemanticsLabel(planLabel), findsOneWidget);
    expect(find.bySemanticsLabel('$planLabel\n$planLabel'), findsNothing);

    final sheetNodes = <SemanticsData>[];
    void visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.flagsCollection.isButton && data.label.isNotEmpty) {
        sheetNodes.add(data);
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    expect(sheetNodes.map((n) => n.label), contains(planLabel));
    for (final data in sheetNodes) {
      expect(
        data.label.contains('\n'),
        isFalse,
        reason: '"${data.label}" is announced twice',
      );
      expect(
        data.flagsCollection.isEnabled,
        Tristate.isTrue,
        reason: '"${data.label}" does not announce itself as enabled',
      );
    }
    handle.dispose();
  });

  testWidgets('the whole Red night mode row toggles, not only its words', (
    tester,
  ) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final toggled = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: SkotiqTheme.dark,
        home: Scaffold(
          bottomNavigationBar: SkotiqBottomNavigation(
            currentRoute: '/imaging',
            onRouteSelected: (_) {},
            onToggleRedNight: toggled.add,
          ),
        ),
      ),
    );
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    final label = tester.getRect(find.text('Red night mode'));
    // Right of the words and above them: row, not label or switch.
    await tester.tapAt(Offset(label.right + 24, label.top - 8));
    await tester.pumpAndSettle();
    expect(toggled, [true]);
  });

  test('Plan and Polar alignment have different glyphs', () {
    expect(AppRoute.planner.icon, isNot(AppRoute.polarAlignment.icon));
  });
}
