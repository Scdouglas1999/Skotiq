import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart' show siteLocationIsSet;

import '../services/tonight_dark_window.dart';
import 'clock_provider.dart';
import 'settings_provider.dart';

/// Tonight at the observing site ([planningNight]): the window the planners
/// rank in and the sequence builder schedules. Null with no site set, or
/// under midnight sun.
final tonightDarkWindowProvider = Provider.autoDispose<PlanningNight?>((ref) {
  final site = ref.watch(appObserverLocationProvider);
  if (site == null || !siteLocationIsSet(site.latitude, site.longitude)) {
    return null;
  }
  return planningNight(
    now: ref.watch(clockProvider).instant,
    latitudeDeg: site.latitude,
    longitudeDeg: site.longitude,
  );
});
