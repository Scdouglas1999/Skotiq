// What the shell reads to decide which rail row is lit.
//
// The rail is a statement about where the operator is, so the location it is
// handed has to be the route on top of the navigator. A `context.push` of a
// route that lives inside the ShellRoute — which is how every Darkroom entry
// point navigates — folds its match into the existing
// shell match, so the top-level match list still ends with the shell and the
// shell's own `matchedLocation` is the rail route the push started from.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:skotiq_app/screens/shell/app_shell.dart';
import 'package:skotiq_app/screens/shell/shell_navigation.dart';
import 'package:skotiq_core/models.dart';

/// A router shaped like the app's: rail destinations and the Darkroom side by
/// side inside one ShellRoute, reached by `go` and by `push` respectively.
({GoRouter router, GlobalKey<NavigatorState> shellKey}) buildRouter() {
  final shellKey = GlobalKey<NavigatorState>();
  final router = GoRouter(
    navigatorKey: GlobalKey<NavigatorState>(),
    initialLocation: '/dashboard',
    routes: [
      ShellRoute(
        navigatorKey: shellKey,
        builder: (context, state, child) => Scaffold(body: child),
        routes: [
          GoRoute(
            path: '/dashboard',
            builder: (_, __) => const Text('dashboard'),
          ),
          GoRoute(
            path: '/analytics',
            builder: (_, __) => const Text('analytics'),
          ),
          GoRoute(
            path: '/imaging',
            builder: (_, __) => const Text('imaging'),
            routes: [
              GoRoute(
                path: 'preview/:id',
                builder: (_, __) => const Text('preview'),
              ),
            ],
          ),
          GoRoute(
              path: '/darkroom', builder: (_, __) => const Text('darkroom')),
          GoRoute(
            path: '/stack-result',
            builder: (_, __) => const Text('stack result'),
          ),
          GoRoute(
            path: '/polar-alignment',
            builder: (_, __) => const Text('polar alignment'),
          ),
        ],
      ),
    ],
  );
  return (router: router, shellKey: shellKey);
}

void main() {
  testWidgets('a declarative move answers with the route it moved to',
      (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    expect(topRouteLocation(built.router), '/dashboard');

    built.router.go('/analytics');
    await tester.pumpAndSettle();
    expect(topRouteLocation(built.router), '/analytics');
    expect(
      ShellNavigation.railIndexFor(topRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.analytics),
    );
  });

  testWidgets(
      'a pushed Darkroom answers with the Darkroom, so the rail lights '
      'Darkroom', (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    built.router.go('/analytics');
    await tester.pumpAndSettle();

    // openDarkroomForMaster pushes from inside the shell.
    unawaited(built.shellKey.currentContext!.push('/darkroom?master=7'));
    await tester.pumpAndSettle();

    expect(topRouteLocation(built.router), '/darkroom');
    // The Darkroom became a rail destination in the Observatory shell, so a
    // pushed Darkroom lights Darkroom. What this case still protects is the
    // reason it was written: `topRouteLocation` must descend to the LEAF
    // match. Reading the shell's own `matchedLocation` answers `/analytics`
    // here, which would light Analytics while the Darkroom is on screen.
    expect(
      ShellNavigation.railIndexFor(topRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.darkroom),
      reason: 'the rail follows the route that is actually painted',
    );
    expect(AppRoute.of(topRouteLocation(built.router))?.screen,
        AppScreen.darkroom);
  });

  testWidgets('a pushed stack result answers the same way', (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    built.router.go('/analytics');
    await tester.pumpAndSettle();
    unawaited(built.shellKey.currentContext!.push('/stack-result'));
    await tester.pumpAndSettle();

    expect(topRouteLocation(built.router), '/stack-result');
    // /stack-result is a Darkroom surface and shares no path prefix with
    // /darkroom, which is why the route table answers this and a prefix walk
    // could not.
    expect(
      ShellNavigation.railIndexFor(topRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.darkroom),
    );
  });

  testWidgets('popping the pushed route hands the rail its row back',
      (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    built.router.go('/analytics');
    await tester.pumpAndSettle();
    unawaited(built.shellKey.currentContext!.push('/darkroom?master=7'));
    await tester.pumpAndSettle();
    built.router.pop();
    await tester.pumpAndSettle();

    expect(topRouteLocation(built.router), '/analytics');
    expect(
      ShellNavigation.railIndexFor(topRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.analytics),
    );
  });

  testWidgets('a sub-route still resolves to its host', (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    built.router.go('/imaging/preview/42');
    await tester.pumpAndSettle();

    expect(topRouteLocation(built.router), '/imaging/preview/42');
    expect(
      ShellNavigation.railIndexFor(topRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.imaging),
    );
  });

  testWidgets(
      'a setup tool pushed over Tonight keeps Tonight lit, and closing it '
      'returns there', (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    unawaited(built.shellKey.currentContext!.push('/polar-alignment'));
    await tester.pumpAndSettle();
    expect(topRouteLocation(built.router), '/polar-alignment');
    expect(railRouteLocation(built.router), '/dashboard');
    expect(
      ShellNavigation.railIndexFor(railRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.tonight),
    );

    built.router.pop();
    await tester.pumpAndSettle();
    expect(topRouteLocation(built.router), '/dashboard');
  });

  testWidgets('a setup tool reached on its own lights Imaging', (tester) async {
    final built = buildRouter();
    addTearDown(built.router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: built.router));
    await tester.pumpAndSettle();

    built.router.go('/polar-alignment');
    await tester.pumpAndSettle();
    expect(
      ShellNavigation.railIndexFor(railRouteLocation(built.router)),
      ShellNavigation.rail.indexOf(AppRoute.imaging),
    );
  });
}
