import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:skotiq_design/skotiq_design.dart';

import '../charts/skotiq_chart.dart';

/// One line on a [SeriesChart].
@immutable
class SeriesChartLine {
  const SeriesChartLine({
    required this.points,
    required this.tone,
    this.axis = ChartValueAxis.left,
    this.dashed = false,
    this.stepped = false,
    this.minY,
    this.maxY,
  });

  /// The samples in time order. A null y is a gap: the line breaks there
  /// rather than bridging, so a missing reading never draws as a value.
  final List<(DateTime, double?)> points;

  final SeriesChartTone tone;
  final ChartValueAxis axis;

  /// Drawn as dashes, for a reference series such as a setpoint.
  final bool dashed;

  /// Drawn as steps (hold the value, then jump), for a series that changes
  /// in discrete moves such as a focuser position.
  final bool stepped;

  /// A fixed range for this line's axis. Null fits the data. When several
  /// lines on one axis fix a bound, the widest fixed bound wins; data outside
  /// a fixed range is clipped at the chart's edge.
  final double? minY;
  final double? maxY;

  @override
  bool operator ==(Object other) =>
      other is SeriesChartLine &&
      other.tone == tone &&
      other.axis == axis &&
      other.dashed == dashed &&
      other.stepped == stepped &&
      other.minY == minY &&
      other.maxY == maxY &&
      listEquals(other.points, points);

  @override
  int get hashCode => Object.hash(
    tone,
    axis,
    dashed,
    stepped,
    minY,
    maxY,
    Object.hashAll(points),
  );
}

/// A dashed vertical at one moment: an autofocus run, a dither.
@immutable
class SeriesChartMarker {
  const SeriesChartMarker(this.at, {this.tone = SeriesChartTone.muted});

  final DateTime at;
  final SeriesChartTone tone;

  @override
  bool operator ==(Object other) =>
      other is SeriesChartMarker && other.at == at && other.tone == tone;

  @override
  int get hashCode => Object.hash(at, tone);
}

/// A dot on one point, e.g. a rejected frame.
@immutable
class SeriesChartHighlight {
  const SeriesChartHighlight(
    this.at,
    this.y, {
    this.axis = ChartValueAxis.left,
    this.tone = SeriesChartTone.error,
  });

  final DateTime at;
  final double y;
  final ChartValueAxis axis;
  final SeriesChartTone tone;

  @override
  bool operator ==(Object other) =>
      other is SeriesChartHighlight &&
      other.at == at &&
      other.y == y &&
      other.axis == axis &&
      other.tone == tone;

  @override
  int get hashCode => Object.hash(at, y, axis, tone);
}

/// Up to three line series against time, for the small charts under the
/// Tonight frame (HFR and stars, guide error, temperature and focus): a bare
/// [SkotiqChart] fitted to the data's own ends.
///
/// It has no axis chrome: no ticks, no grid, no numbers. The caption beside
/// the chart carries the values, so the plot only has to carry the shape. A
/// null y is a gap, [markers] are dashed verticals, [highlights] are dots,
/// and a line on [ChartValueAxis.right] gets its own vertical scale.
///
/// The chart fills the width it is given and is [height] tall.
class SeriesChart extends StatelessWidget {
  const SeriesChart({
    super.key,
    required this.lines,
    this.markers = const <SeriesChartMarker>[],
    this.highlights = const <SeriesChartHighlight>[],
    this.from,
    this.to,
    this.zeroLineY,
    this.height = 70,
    required this.semanticLabel,
  }) : assert(lines.length <= maxLines, 'SeriesChart draws at most 3 lines');

  /// The lines, painted in order (the first one lowest).
  final List<SeriesChartLine> lines;

  final List<SeriesChartMarker> markers;
  final List<SeriesChartHighlight> highlights;

  /// The time range. Null fits the lines' data.
  final DateTime? from;
  final DateTime? to;

  /// A horizontal reference on the left axis, e.g. zero guide error.
  final double? zeroLineY;

  final double height;

  /// One sentence that says what the chart shows, built from the same data.
  final String semanticLabel;

  /// The most lines one chart draws.
  static const int maxLines = 3;

  static const double strokeWidth = 1.5;

  /// A highlight's radius. A point standing alone between two gaps is drawn
  /// as a dot of [strokeWidth] instead, so it does not vanish.
  static const double highlightRadius = 2.5;

  @override
  Widget build(BuildContext context) {
    final colors = context.skotiqColors;
    final scale = SeriesChartScale(
      lines: lines,
      highlights: highlights,
      from: from,
      to: to,
      zeroLineY: zeroLineY,
    );
    final range = scale.timeRange;
    return SkotiqChart(
      bare: true,
      readout: false,
      emptyText: null,
      height: height,
      semanticLabel: semanticLabel,
      x: scale.layout.x,
      y: scale.layout.y,
      y2: scale.layout.y2,
      series: scale.layout.series,
      rules: <ChartRule>[
        if (zeroLineY != null)
          ChartRule.y(zeroLineY!, ink: colors.borderHighlight, dashed: false),
        if (range != null)
          for (final marker in markers)
            ChartRule.x(
              marker.at.millisecondsSinceEpoch.toDouble(),
              tone: marker.tone,
            ),
      ],
      marks: <ChartMark>[
        if (range != null)
          for (final h in highlights)
            ChartMark(
              Offset(h.at.millisecondsSinceEpoch.toDouble(), h.y),
              axis: h.axis,
              tone: h.tone,
              radius: highlightRadius,
            ),
      ],
    );
  }
}

/// Where a [SeriesChart] puts things: its time range, each axis's value
/// range and the pixel of a value. Public so the scales drawn beside a chart
/// sit level with the values they name.
class SeriesChartScale {
  SeriesChartScale({
    required this.lines,
    this.highlights = const <SeriesChartHighlight>[],
    this.from,
    this.to,
    this.zeroLineY,
  });

  final List<SeriesChartLine> lines;
  final List<SeriesChartHighlight> highlights;
  final DateTime? from;
  final DateTime? to;
  final double? zeroLineY;

  /// The time range drawn, in milliseconds since the epoch, or null when
  /// there is nothing to place on it. Every sample of every line counts,
  /// gaps included.
  late final (int, int)? timeRange = _timeRange();

  /// The chart layout these lines draw with. Highlights count toward the
  /// value ranges, as the zero line does toward the left one.
  late final ChartLayout layout = _layout();

  (int, int)? _timeRange() {
    var lo = from?.millisecondsSinceEpoch;
    var hi = to?.millisecondsSinceEpoch;
    if (lo == null || hi == null) {
      int? dataLo;
      int? dataHi;
      for (final line in lines) {
        for (final point in line.points) {
          final t = point.$1.millisecondsSinceEpoch;
          if (dataLo == null || t < dataLo) dataLo = t;
          if (dataHi == null || t > dataHi) dataHi = t;
        }
      }
      lo ??= dataLo;
      hi ??= dataHi;
    }
    if (lo == null || hi == null) return null;
    return (lo, hi);
  }

  ChartLayout _layout() {
    final range = timeRange;
    ChartAxis valueAxis(ChartValueAxis axis) {
      double? lo;
      double? hi;
      for (final line in lines) {
        if (line.axis != axis) continue;
        final lineLo = line.minY;
        final lineHi = line.maxY;
        if (lineLo != null && (lo == null || lineLo < lo)) lo = lineLo;
        if (lineHi != null && (hi == null || lineHi > hi)) hi = lineHi;
      }
      return ChartAxis(min: lo, max: hi, fit: ChartFit.data);
    }

    final zero = zeroLineY;
    return ChartLayout(
      bare: true,
      x: ChartAxis(min: range?.$1.toDouble(), max: range?.$2.toDouble()),
      y: valueAxis(ChartValueAxis.left),
      y2: valueAxis(ChartValueAxis.right),
      series: <ChartSeries>[
        for (final line in lines)
          ChartSeries(
            points: <Offset>[
              for (final (t, y) in line.points)
                Offset(t.millisecondsSinceEpoch.toDouble(), y ?? double.nan),
            ],
            tone: line.tone,
            axis: line.axis,
            kind: line.stepped ? ChartSeriesKind.step : ChartSeriesKind.line,
            dashed: line.dashed,
            strokeWidth: SeriesChart.strokeWidth,
          ),
      ],
      rules: <ChartRule>[if (zero != null) ChartRule.y(zero, dashed: false)],
      marks: <ChartMark>[
        for (final h in highlights)
          ChartMark(
            Offset(h.at.millisecondsSinceEpoch.toDouble(), h.y),
            axis: h.axis,
          ),
      ],
    );
  }

  /// The value range of [axis] as (low, high), or null when no line,
  /// highlight or zero line uses it.
  (double, double)? valueRange(ChartValueAxis axis) {
    final range = layout.valueRange(axis);
    return range == null ? null : (range.min, range.max);
  }

  /// The x of [t] in a chart [width] wide, or null with no time range.
  double? xOf(DateTime t, double width) {
    if (timeRange == null) return null;
    return layout.xOf(
      t.millisecondsSinceEpoch.toDouble(),
      Rect.fromLTWH(0, 0, width, 0),
    );
  }

  /// The y of [value] on [axis] in a chart [height] tall, or null when the
  /// axis has no range.
  double? yOf(double value, ChartValueAxis axis, double height) =>
      layout.yOf(value, axis, _plot(height));

  Rect _plot(double height) => layout.plotRect(
    Size(0, height),
    leftLabelWidth: 0,
    rightLabelWidth: 0,
    labelHeight: 0,
  );
}
