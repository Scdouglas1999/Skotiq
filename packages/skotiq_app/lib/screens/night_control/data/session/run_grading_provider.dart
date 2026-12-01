// What Tonight shows of the run's own events.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

/// The exposure decision Tonight shows: the newest, while the run adapts its
/// exposures to the sky at all.
final nightAdaptiveExposureProvider = Provider<AdaptiveExposureEvent?>((ref) {
  final decision = ref.watch(runAdaptiveExposureProvider);
  return decision?.reason == AdaptiveExposureReason.disabled ? null : decision;
});
