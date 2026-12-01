// The flat wizard is a setup tool opened over another screen: its Back
// returns there, and opened on its own it leaves for Imaging.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/screens/flat_wizard/flat_wizard_screen.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../harness/harness.dart';

Future<GoRouter> _pump(WidgetTester tester, String initial) async {
  final router = GoRouter(
    initialLocation: initial,
    routes: <RouteBase>[
      GoRoute(
        path: '/dashboard',
        builder: (_, __) => const Scaffold(body: Text('tonight')),
      ),
      GoRoute(
        path: '/imaging',
        builder: (_, __) => const Scaffold(body: Text('imaging')),
      ),
      GoRoute(
        path: '/flat-wizard',
        builder: (_, __) => const Scaffold(body: FlatWizardScreen()),
      ),
    ],
  );
  addTearDown(router.dispose);
  await pumpAppScreen(
    tester,
    MaterialApp.router(theme: SkotiqTheme.dark, routerConfig: router),
    size: const Size(1600, 900),
    settle: false,
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return router;
}

Future<void> _tapBack(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(SkotiqButton, 'Back'));
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Back returns to the screen the wizard was opened over',
      (tester) async {
    final router = await _pump(tester, '/dashboard');
    unawaited(router.push('/flat-wizard'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Flat wizard'), findsOneWidget);

    await _tapBack(tester);
    expect(find.text('tonight'), findsOneWidget);
  });

  testWidgets('opened on its own, Back leaves for Imaging', (tester) async {
    await _pump(tester, '/flat-wizard');
    await _tapBack(tester);
    expect(find.text('imaging'), findsOneWidget);
  });

  testWidgets('the header actions are all the small button', (tester) async {
    await _pump(tester, '/flat-wizard');
    final header = find.byType(PageHeader);
    final buttons = tester.widgetList<SkotiqButton>(
      find.descendant(of: header, matching: find.byType(SkotiqButton)),
    );
    expect(
      buttons.map((b) => b.label),
      containsAll(<String>['Back', 'Start capture']),
    );
    for (final button in buttons) {
      expect(button.size, ButtonSize.small, reason: button.label);
    }
  });
}
