import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../router/app_router.dart';

/// A context below the app's root Navigator, for prompts raised from outside
/// a routed screen: the startup launchers, the update manager and the
/// questions core asks through an override. Null when the app has no window
/// yet.
///
/// The launchers wrap `MaterialApp.router`, so their own context cannot find
/// the Navigator rendered in their child; [from] is used when it can (a
/// launcher placed inside an app, as tests do).
BuildContext? appUiContext(
  T Function<T>(ProviderListenable<T> provider) read, [
  BuildContext? from,
]) {
  if (from != null && Navigator.maybeOf(from) != null) return from;
  final navigatorKey = read(appRouterProvider).routerDelegate.navigatorKey;
  return navigatorKey.currentState?.overlay?.context ??
      navigatorKey.currentContext;
}
