// The Guide tab's numbers: the guide RMS PHD2 shows, the peak over the
// samples the center chart draws, the plan's dither cadence, and a few
// formatters.
//
// The distances are computed in guide-camera pixels and shown in arcseconds
// only when the guider reports its pixel scale (plan N4).
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/settings.dart' show ditherCadenceFor;

import '../../../../utils/guide_distance.dart';
import '../../data/plan/night_plan_inputs.dart';
import '../../data/plan/plan_steps_provider.dart';
import '../../data/session/guide_series_provider.dart';

/// The guide RMS PHD2 shows ([guideStatsProvider]) and the peak and count of
/// the recent guide samples. Null fields when there are no samples; a null
/// RMS while guiding has not measured a step since it started.
@immutable
class NightGuideRms {
  const NightGuideRms(
      {this.ra, this.dec, this.total, this.peak, this.count = 0});

  final double? ra;
  final double? dec;
  final double? total;

  /// The largest single-step distance from the lock position.
  final double? peak;
  final int count;
}

final nightGuideRmsProvider = Provider<NightGuideRms>((ref) {
  final samples = ref.watch(nightGuideRecentSamplesProvider);
  if (samples.isEmpty) return const NightGuideRms();
  final stats = ref.watch(guideStatsProvider);
  final measured = stats.frameCount > 0;
  final peak = samples.fold<double>(
    0,
    (worst, s) =>
        math.max(worst, math.sqrt(s.raPx * s.raPx + s.decPx * s.decPx)),
  );
  return NightGuideRms(
    ra: measured ? stats.rmsRa : null,
    dec: measured ? stats.rmsDec : null,
    total: measured ? stats.rmsTotal : null,
    peak: peak,
    count: samples.length,
  );
});

/// How many frames the run dithers after: the running light step's, else the
/// first light step's, else a dither-interval trigger's, by the run's own
/// rule ([ditherCadenceFor]). A run with no plan loaded yet takes the app's
/// dither setting. Null when nothing dithers.
final nightDitherEveryProvider = Provider<int?>((ref) {
  final settings = ref.watch(appSettingsProvider).valueOrNull;
  bool isLightStep(SequenceNode node) =>
      (node is ExposureNode && node.frameType == FrameType.light) ||
      node is SmartExposureNode;

  final active = ref.watch(nightActiveStepProvider)?.node;
  if (active is ExposureNode || active is SmartExposureNode) {
    final filter =
        ref.watch(sequenceProgressProvider.select((p) => p.currentFilter));
    return ditherCadenceFor(active!, settings, filter: filter);
  }
  final tree = ref.watch(nightPlanTreeProvider);
  if (tree == null) {
    return settings != null &&
            settings.ditherEnabled &&
            settings.ditherEveryFrames > 0
        ? settings.ditherEveryFrames
        : null;
  }
  for (final entry in tree.steps) {
    if (isLightStep(entry.node)) return ditherCadenceFor(entry.node, settings);
  }
  for (final entry in tree.entries) {
    final node = entry.node;
    if (node is RecoveryNode &&
        node.triggerType == TriggerType.ditherInterval &&
        node.triggerEveryNFrames > 0) {
      return node.triggerEveryNFrames;
    }
  }
  return null;
});

/// A guide distance in arcseconds when [arcsecPerPixel] is known, else in
/// pixels; null stays null.
String? formatGuide(double? px, double? arcsecPerPixel) =>
    px == null || !px.isFinite ? null : guideDistanceText(px, arcsecPerPixel);

/// `0.31 px`; null stays null.
String? formatPx(double? px, {int decimals = 2}) =>
    px == null || !px.isFinite ? null : '${px.toStringAsFixed(decimals)} px';

/// `8.2k`, `950`: a star mass.
String formatMass(double mass) => mass >= 10000
    ? '${(mass / 1000).toStringAsFixed(0)}k'
    : mass >= 1000
        ? '${(mass / 1000).toStringAsFixed(1)}k'
        : mass.toStringAsFixed(0);
