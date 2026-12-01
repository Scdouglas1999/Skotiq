// Overview's "Last frame" block: the latest frame's numbers and how each
// compares with the night's median.
//
// HFR, eccentricity and stars are the run's measurement of the frame, from
// its captured_images row; the rest come from `currentImageProvider` (the
// full ImageStats of the frame on screen). The medians come from wherever the
// night actually kept that metric: HFR, eccentricity, stars and background
// noise from the session's captured_images rows, FWHM, SNR and the median
// level only from the in-memory session list, which holds them on the host
// and not at all on a remote viewer. A metric the night has no median for
// shows its value with no delta; nothing is compared against a made-up
// baseline.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../../../../services/run_dashboard_providers.dart'
    show runDashboardActiveTargetProvider;
import '../../night_control_contracts.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_ui/skotiq_ui.dart' show MetricGridTone;
import '../../../../services/night_session/night_session_frames.dart';
import '../../night_format.dart';
import 'session_readings.dart';

/// Which way is better for a metric.
enum _Better { lower, higher, neither }

/// A delta smaller than this share of the median is noise and stays neutral.
const double _improvementShare = 0.01;

/// A change for the worse beyond this share of the median is flagged.
const double _worseningShare = 0.10;

MetricVm _metric(
  String key, {
  required double? value,
  required double? median,
  required int decimals,
  required _Better better,
  String unit = '',
}) {
  final label = NightText(key);
  if (value == null || !value.isFinite) return MetricVm(label: label);
  final text = '${nightFixed(value, decimals)}$unit';
  if (median == null) return MetricVm(label: label, value: text);
  final delta = value - median;
  var tone = MetricGridTone.neutral;
  final scale = median.abs();
  if (better != _Better.neither && scale > 0) {
    final improving = better == _Better.lower ? delta < 0 : delta > 0;
    final share = delta.abs() / scale;
    if (improving && share >= _improvementShare) {
      tone = MetricGridTone.good;
    } else if (!improving && share >= _worseningShare) {
      tone = MetricGridTone.warning;
    }
  }
  return MetricVm(
    label: label,
    value: text,
    delta: nightSignedDelta(delta, decimals),
    deltaTone: tone,
  );
}

final nightLastFrameProvider = Provider<NightLastFrameVm?>((ref) {
  // An autofocus or solve frame on screen is not the night's last frame:
  // the newest light row stands in for it, as it does with nothing shown.
  final shown = ref.watch(currentImageProvider);
  final current = shown != null && shown.isUtilityFrame ? null : shown;
  final lights = ref.watch(nightSessionLightRowsProvider);
  if (current == null && lights.isEmpty) return null;

  final frameNumber = current == null
      ? lights.length
      : nightFrameNumberForPath(lights, current.filePath);
  final row = frameNumber == null ? null : lights[frameNumber - 1];

  // The frame's HFR, eccentricity and star count are the run's: what its
  // grader judged and its reject reason quotes, kept on the frame's row.
  // Without a row (a frame no run graded) the frame on screen stands in.
  final stats = current?.stats;
  final graded = row != null && row.hfr != null;
  final hfr = graded ? row.hfr : stats?.hfr;
  final eccentricity = graded ? row.eccentricity : stats?.eccentricity;
  final stars = graded ? row.starCount : (stats?.starCount ?? row?.starCount);
  final noise = stats?.noise ?? row?.noise;

  final kept = lights.where((r) => r.isAccepted);
  final memory = ref
      .watch(sessionImagesProvider)
      .map((image) => image.stats)
      .whereType<ImageStats>()
      .toList(growable: false);

  String? solve;
  final target = ref.watch(runDashboardActiveTargetProvider);
  final solvedRa = row?.solvedRa;
  final solvedDec = row?.solvedDec;
  if (target != null &&
      row != null &&
      row.isPlateSolved &&
      solvedRa != null &&
      solvedDec != null) {
    solve = AngleFormat.arcsec(AstronomyCalculations.angularSeparation(
          ra1Deg: solvedRa * 15.0,
          dec1Deg: solvedDec,
          ra2Deg: target.raHours * 15.0,
          dec2Deg: target.decDegrees,
        ) *
        3600);
  }

  final histogram = current?.histogram;
  final verdict = ref.watch(nightFrameRunVerdictProvider(row?.filePath));
  return NightLastFrameVm(
    frameNumber: frameNumber,
    accepted: verdict?.accepted,
    rejectReason: verdict?.reason,
    histogram: histogram == null || histogram.isEmpty ? null : histogram,
    metrics: <MetricVm>[
      _metric(
        'nightSessionMetricHfr',
        value: hfr,
        median: nightMedian(kept.map((r) => r.hfr)),
        decimals: 2,
        better: _Better.lower,
      ),
      _metric(
        'nightSessionMetricFwhm',
        value: stats?.fwhm,
        median: nightMedian(memory.map((s) => s.fwhm)),
        decimals: 2,
        better: _Better.lower,
      ),
      _metric(
        'nightSessionMetricEcc',
        value: eccentricity,
        median: nightMedian(kept.map((r) => r.eccentricity)),
        decimals: 2,
        better: _Better.lower,
      ),
      _metric(
        'nightSessionMetricStars',
        value: stars?.toDouble(),
        median: nightMedian(kept.map((r) => r.starCount?.toDouble())),
        decimals: 0,
        better: _Better.higher,
      ),
      _metric(
        'nightSessionMetricMedian',
        value: stats?.median,
        median: nightMedian(memory.map((s) => s.median)),
        decimals: 0,
        better: _Better.neither,
      ),
      _metric(
        'nightSessionMetricBgSigma',
        value: noise,
        median: nightMedian(kept.map((r) => r.noise)),
        decimals: 1,
        better: _Better.lower,
      ),
      _metric(
        'nightSessionMetricSnr',
        value: stats?.snr,
        median: nightMedian(memory.map((s) => s.snr)),
        decimals: 1,
        better: _Better.higher,
      ),
      MetricVm(
        label: const NightText('nightSessionMetricOffTarget'),
        value: solve,
      ),
    ],
  );
});
