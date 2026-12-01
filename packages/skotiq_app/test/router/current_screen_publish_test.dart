// The screen the operator is looking at reaches currentScreenProvider from the
// router, on every move, so a notice about that screen stays quiet there.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/router/app_router.dart';
import 'package:skotiq_app/screens/shell/app_shell.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import '../harness/mock_database.dart' show inMemoryDatabaseOverride;

({GoRouter router, GlobalKey<NavigatorState> shellKey}) _router(
  String initialLocation,
) {
  final shellKey = GlobalKey<NavigatorState>();
  Widget page(String name) => Text(name);
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      ShellRoute(
        navigatorKey: shellKey,
        builder: (context, state, child) => Scaffold(body: child),
        routes: [
          for (final path in [
            '/dashboard',
            '/imaging',
            '/planner',
            '/darkroom',
            '/session-review',
          ])
            GoRoute(path: path, builder: (_, __) => page(path)),
        ],
      ),
    ],
  );
  return (router: router, shellKey: shellKey);
}

/// Shows the published screen, so a write during a build would be caught.
class _ScreenLabel extends ConsumerWidget {
  const _ScreenLabel();

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      Text('screen: ${ref.watch(currentScreenProvider)?.name}');
}

Future<ProviderContainer> _pump(WidgetTester tester, GoRouter router) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  publishScreenShown(
    router,
    (screen) => container.read(currentScreenProvider.notifier).state = screen,
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        builder: (context, child) => Column(
          children: [const _ScreenLabel(), Expanded(child: child!)],
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('the first location is published once the router resolves it',
      (tester) async {
    final built = _router('/imaging');
    addTearDown(built.router.dispose);
    final container = await _pump(tester, built.router);

    expect(container.read(currentScreenProvider), AppScreen.imaging);
    expect(find.text('screen: imaging'), findsOneWidget);
  });

  testWidgets('a move, a push over it and the pop back are each published',
      (tester) async {
    final built = _router('/dashboard');
    addTearDown(built.router.dispose);
    final container = await _pump(tester, built.router);
    expect(container.read(currentScreenProvider), AppScreen.dashboard);

    built.router.go('/imaging');
    await tester.pumpAndSettle();
    expect(container.read(currentScreenProvider), AppScreen.imaging);

    unawaited(built.shellKey.currentContext!.push('/darkroom?master=3'));
    await tester.pumpAndSettle();
    expect(container.read(currentScreenProvider), AppScreen.darkroom);

    built.router.pop();
    await tester.pumpAndSettle();
    expect(container.read(currentScreenProvider), AppScreen.imaging);
    expect(find.text('screen: imaging'), findsOneWidget);
  });

  testWidgets("Plan's tabs are screens of their own", (tester) async {
    final built = _router('/dashboard');
    addTearDown(built.router.dispose);
    final container = await _pump(tester, built.router);

    for (final (location, screen) in [
      ('/planner?tab=planetarium', AppScreen.planetarium),
      ('/planner?tab=framing', AppScreen.framing),
      ('/planner?tab=targets', AppScreen.planTargets),
      ('/planner?tab=scheduler', AppScreen.planTargets),
      ('/planner?tab=discover', AppScreen.planner),
      ('/planner', AppScreen.planner),
    ]) {
      built.router.go(location);
      await tester.pumpAndSettle();
      expect(container.read(currentScreenProvider), screen, reason: location);
    }
  });

  testWidgets('a pushed page answers with its own tab', (tester) async {
    final built = _router('/dashboard');
    addTearDown(built.router.dispose);
    final container = await _pump(tester, built.router);

    unawaited(
      built.shellKey.currentContext!.push('/planner?tab=planetarium'),
    );
    await tester.pumpAndSettle();
    expect(container.read(currentScreenProvider), AppScreen.planetarium);
  });

  testWidgets('a page that is no screen publishes none', (tester) async {
    final built = _router('/dashboard');
    addTearDown(built.router.dispose);
    final container = await _pump(tester, built.router);

    built.router.go('/session-review');
    await tester.pumpAndSettle();
    expect(container.read(currentScreenProvider), isNull);
  });

  test("the app's router publishes through the same listener", () async {
    final container =
        ProviderContainer(overrides: [inMemoryDatabaseOverride()]);
    addTearDown(container.dispose);
    final router = container.read(appRouterProvider);
    addTearDown(router.dispose);

    await router.routerDelegate.setNewRoutePath(
      router.configuration.findMatch(Uri.parse('/weather')),
    );
    await Future<void>.delayed(Duration.zero);
    expect(container.read(currentScreenProvider), AppScreen.weather);
  });
}
