import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../router/planner_route.dart' show DiscoverView;

/// The views other features lend the Plan destination as tabs: Framing,
/// Planetarium and the discovery surfaces. The route table builds them
/// (`planTabViews` in router/app_router.dart), so Plan imports no other
/// feature's screen.
@immutable
class PlanTabViews {
  const PlanTabViews({
    required this.framing,
    required this.planetarium,
    required this.discover,
    required this.refreshDiscover,
  });

  final Widget Function() framing;
  final Widget Function() planetarium;

  /// The discovery surface for [DiscoverView].
  final Widget Function(DiscoverView view) discover;

  /// Re-reads the discovery surface for [DiscoverView].
  final void Function(DiscoverView view, WidgetRef ref) refreshDiscover;
}
