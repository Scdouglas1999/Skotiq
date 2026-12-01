import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:skotiq_design/skotiq_design.dart';

import '../../charts/skotiq_chart.dart';

/// One measured focus sample: a focuser position and the star size there.
class VCurveSample {
  const VCurveSample({
    required this.position,
    required this.hfr,
    this.isRejected = false,
  });

  final int position;
  final double hfr;

  /// The curve fit left this sample out. It is drawn hollow and the line
  /// skips it.
  final bool isRejected;
}

/// The focuser positions the x-axis must cover even before samples reach
/// them, so a scan in flight does not rescale as it goes.
class VCurvePositionRange {
  const VCurvePositionRange({required this.min, required this.max});

  final int min;
  final int max;
}

/// One focus curve on a [VCurveChart].
///
/// The live autofocus draws one series, the run's accent with the best
/// sampled point ringed in `success`. The focuser backlash calibration draws
/// two on shared axes, one per approach direction, each with its own fitted
/// vertex: the gap between the two vertices is the backlash.
///
/// The fitted vertex is a different mark from the best sampled point. A
/// parabola's vertex almost never lands on a sample, so drawing it as a
/// ringed data point would claim a measurement at a position that was never
/// exposed.
class VCurveSeries {
  const VCurveSeries({
    required this.points,
    required this.color,
    this.label,
    this.vertexPosition,
    this.vertexColor,
    this.showVertexGuide = false,
    this.highlightLatest = false,
  });

  /// Samples in this series, in acquisition order. The line is drawn in
  /// POSITION order; `highlightLatest` reads the acquisition order.
  final List<VCurveSample> points;

  /// The series line and point color. Callers pass this through
  /// `SkotiqChartColors.forTheme` so red night stays on the red axis.
  final Color color;

  /// Legend/semantics name for this series, e.g. 'From below'.
  final String? label;

  /// The fitted optimum, if one has been derived. Need not coincide with a
  /// sample.
  final int? vertexPosition;

  /// Color of the vertex mark. Defaults to [color] — the autofocus overlay
  /// passes `success` instead, because there the vertex is the RESULT rather
  /// than one of two things being compared.
  final Color? vertexColor;

  /// Mark a [vertexPosition] that falls BETWEEN samples, with a guide line and
  /// a diamond on the curve.
  ///
  /// Off for the overlay, where a vertical rule through a 200px-tall chart is
  /// noise for a single curve and an off-sample best position has always simply
  /// gone unmarked. On for the calibration, where the horizontal distance
  /// between the two guides is the number being reported. A vertex that lands
  /// exactly on a sample is ringed either way.
  final bool showVertexGuide;

  /// Ring the most recently acquired point — the "we are here now" mark for a
  /// scan in flight.
  final bool highlightLatest;
}

/// How much room the chart has, which decides the label size.
enum VCurveChartDensity {
  /// A small panel or the floating autofocus overlay: 9 px labels, tight
  /// gutters.
  compact,

  /// A dialog or panel chart with room for the type scale.
  expanded,
}

/// Focus curves (HFR against focuser position) on shared axes, drawn by
/// [SkotiqChart].
///
/// Shared axes are not a convenience here: two curves measured on different
/// scales would make the vertex gap meaningless. Each series is a line
/// through the samples the fit kept, in position order, with every sample
/// marked: hollow when the fit left it out, ringed when it is the vertex or
/// the latest reading. A canvas is invisible to assistive technology, so the
/// chart also states how many points each series holds and where its optimum
/// landed.
class VCurveChart extends StatelessWidget {
  const VCurveChart({
    super.key,
    required this.series,
    this.focusRange,
    this.density = VCurveChartDensity.expanded,
    this.semanticsLabel,
    this.axisTitles = true,
  });

  final List<VCurveSeries> series;

  /// The commanded scan range. When given it fixes the x-axis so the curve
  /// does not rescale under itself as points arrive.
  final VCurvePositionRange? focusRange;
  final VCurveChartDensity density;

  /// Overrides the generated description. Give one when the surrounding panel
  /// already states the numbers and a second reading would be repetition.
  final String? semanticsLabel;

  /// Whether the axes carry their `HFR` and `Position` titles. A cell whose
  /// heading already names the curve leaves them off for plot height.
  final bool axisTitles;

  static const double _pointRadius = 3;
  static const double _latestRadius = 4;
  static const double _latestRingRadius = 7;
  static const double _vertexRadius = 5;
  static const double _vertexRingRadius = 8;

  String _describe() {
    final parts = <String>[];
    for (final s in series) {
      if (s.points.isEmpty) continue;
      final name = s.label ?? 'Focus curve';
      final vertex = s.vertexPosition;
      final left = s.points.where((p) => p.isRejected).length;
      final count = left == 0
          ? '${s.points.length} points'
          : '${s.points.length} points, $left left out of the fit';
      parts.add(
        vertex == null ? '$name: $count' : '$name: $count, optimum at $vertex',
      );
    }
    if (parts.isEmpty) return 'Focus curve chart, no points yet';
    return 'Focus curve chart. ${parts.join('. ')}.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final all = <VCurveSample>[for (final s in series) ...s.points];
    final chartSeries = <ChartSeries>[];
    final rules = <ChartRule>[];
    final marks = <ChartMark>[];
    for (final s in series) {
      _add(s, colors, chartSeries, rules, marks);
    }

    // The x-axis spans the commanded range when there is one, and otherwise
    // the samples. Fitted vertices are folded in as well: a vertex that fell
    // outside the scan is exactly the case `vertex_outside_scan` refuses on,
    // and clipping it off the chart would hide the evidence.
    final positions = <int>[
      for (final p in all) p.position,
      for (final s in series)
        if (s.vertexPosition != null) s.vertexPosition!,
      if (focusRange != null) ...[focusRange!.min, focusRange!.max],
    ];
    if (all.isEmpty) {
      return Semantics(
        label: semanticsLabel ?? _describe(),
        excludeSemantics: true,
        child: const SizedBox.expand(),
      );
    }
    final minPos = positions.reduce(math.min).toDouble();
    final maxPos = positions.reduce(math.max).toDouble();
    final x = ChartAxis(
      min: minPos,
      max: maxPos,
      ticks: <double>[minPos, maxPos],
      format: _positionLabel,
      title: axisTitles ? 'Position' : null,
    );
    final minHfr = all.map((p) => p.hfr).reduce(math.min);
    final maxHfr = all.map((p) => p.hfr).reduce(math.max);
    final pad = (maxHfr - minHfr) * 0.15;
    final low = math.max(0.0, minHfr - pad);
    final high = maxHfr + pad;
    // One HFR so far has no span of its own: fit it with room around it.
    final y = high > low
        ? ChartAxis(
            min: low,
            max: high,
            ticks: <double>[low, high],
            format: _hfrLabel,
            title: axisTitles ? 'HFR' : null,
          )
        : ChartAxis(
            fit: ChartFit.data,
            format: _hfrLabel,
            title: axisTitles ? 'HFR' : null,
          );

    return SkotiqChart(
      semanticLabel: semanticsLabel ?? _describe(),
      series: chartSeries,
      rules: rules,
      marks: marks,
      x: x,
      y: y,
      dense: density == VCurveChartDensity.compact,
      emptyText: null,
    );
  }

  void _add(
    VCurveSeries s,
    SkotiqColors colors,
    List<ChartSeries> chartSeries,
    List<ChartRule> rules,
    List<ChartMark> marks,
  ) {
    if (s.points.isEmpty) return;

    // Points the fit left out stay on the chart, hollow and gray, but the
    // line skips them: drawn through, a few falsely low dropouts turn the V
    // into a W. The line runs in position order, so the from-above scan,
    // acquired descending, still draws a clean V.
    final kept = s.points.where((p) => !p.isRejected).toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    chartSeries.add(
      ChartSeries(
        points: <Offset>[
          for (final p in kept) Offset(p.position.toDouble(), p.hfr),
        ],
        label: s.label,
        ink: s.color,
        strokeWidth: 2,
      ),
    );

    final vertexColor = s.vertexColor ?? s.color;
    for (var i = 0; i < s.points.length; i++) {
      final p = s.points[i];
      final at = Offset(p.position.toDouble(), p.hfr);
      final isLatest = s.highlightLatest && i == s.points.length - 1;
      if (p.isRejected) {
        marks.add(
          ChartMark(
            at,
            shape: ChartMarkShape.ring,
            ink: colors.textMuted.withValues(alpha: 0.8),
            radius: isLatest ? _latestRadius : _pointRadius,
          ),
        );
      } else if (s.vertexPosition != null && p.position == s.vertexPosition) {
        marks
          ..add(ChartMark(at, ink: vertexColor, radius: _vertexRadius))
          ..add(
            ChartMark(
              at,
              shape: ChartMarkShape.ring,
              ink: vertexColor,
              radius: _vertexRingRadius,
              strokeWidth: 2,
            ),
          );
      } else if (isLatest) {
        marks
          ..add(ChartMark(at, ink: s.color, radius: _latestRadius))
          ..add(
            ChartMark(
              at,
              shape: ChartMarkShape.ring,
              ink: s.color.withValues(alpha: 0.4),
              radius: _latestRingRadius,
              strokeWidth: 2,
            ),
          );
      } else {
        marks.add(ChartMark(at, ink: s.color, radius: _pointRadius));
      }
    }

    // A fitted vertex between samples: a guide at its position and a diamond
    // on the drawn curve there, so the mark sits on the curve the operator
    // can see rather than at a fitted minimum they cannot.
    final vertex = s.vertexPosition;
    if (vertex == null || !s.showVertexGuide || kept.isEmpty) return;
    if (kept.any((p) => p.position == vertex)) return;
    rules.add(
      ChartRule.x(
        vertex.toDouble(),
        ink: vertexColor.withValues(alpha: 0.45),
        dashed: false,
      ),
    );
    marks.add(
      ChartMark(
        Offset(vertex.toDouble(), _interpolatedHfr(kept, vertex)),
        shape: ChartMarkShape.diamond,
        ink: vertexColor,
        radius: _vertexRadius,
        strokeWidth: 2,
      ),
    );
  }

  static double _interpolatedHfr(List<VCurveSample> sorted, int position) {
    if (position <= sorted.first.position) return sorted.first.hfr;
    if (position >= sorted.last.position) return sorted.last.hfr;
    for (var i = 1; i < sorted.length; i++) {
      final a = sorted[i - 1];
      final b = sorted[i];
      if (position > b.position) continue;
      final span = (b.position - a.position).toDouble();
      if (span == 0) return a.hfr;
      final t = (position - a.position) / span;
      return a.hfr + (b.hfr - a.hfr) * t;
    }
    return sorted.last.hfr;
  }

  static String _hfrLabel(double value) => value.toStringAsFixed(1);

  static String _positionLabel(double value) => _grouped(value.round());

  /// `45 484`: thousands grouped with a no-break space.
  static String _grouped(int value) {
    final digits = value.abs().toString();
    final buffer = StringBuffer(value < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write('\u00a0');
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }
}
