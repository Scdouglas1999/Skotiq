part of '../focus_model_curve_card.dart';

/// (position, HFR) samples colored by their temperature, with the focus
/// model's best position at the median sample temperature and the focuser's
/// current position marked.
class _HfrScatterChart extends StatelessWidget {
  final List<FocusHistoryPoint> points;
  final FocusModel? model;
  final int? currentPosition;
  final SkotiqColors colors;

  const _HfrScatterChart({
    required this.points,
    required this.model,
    required this.currentPosition,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceAlt,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(SkotiqTokens.radiusLg),
      ),
      padding: const EdgeInsets.all(SkotiqTokens.spaceSm),
      child: points.isEmpty ? const SizedBox.expand() : _chart(),
    );
  }

  Widget _chart() {
    double minPos = points.first.focusPosition.toDouble();
    double maxPos = minPos;
    double minHfr = points.first.hfr;
    double maxHfr = minHfr;
    double minTemp = points.first.temperatureCelsius;
    double maxTemp = minTemp;
    for (final p in points) {
      minPos = math.min(minPos, p.focusPosition.toDouble());
      maxPos = math.max(maxPos, p.focusPosition.toDouble());
      minHfr = math.min(minHfr, p.hfr);
      maxHfr = math.max(maxHfr, p.hfr);
      minTemp = math.min(minTemp, p.temperatureCelsius);
      maxTemp = math.max(maxTemp, p.temperatureCelsius);
    }

    // Pad the ranges so points do not sit on the axes. HFR is never negative.
    final posRange = maxPos - minPos;
    final hfrRange = maxHfr - minHfr;
    final posPad = posRange < 10 ? 50.0 : posRange * 0.08;
    final hfrPad = hfrRange < 0.5 ? 0.5 : hfrRange * 0.15;
    minPos -= posPad;
    maxPos += posPad;
    minHfr = math.max(0, minHfr - hfrPad);
    maxHfr += hfrPad;

    final rules = <ChartRule>[];
    final marks = <ChartMark>[];

    // The model is `position = intercept + slope * temperature`; its best
    // position is the prediction at the median sample temperature, the spot
    // the model trusts most under current conditions.
    final fit = model;
    if (fit != null) {
      final predicted = fit.predictPosition(_medianTemp(points));
      if (predicted >= minPos && predicted <= maxPos) {
        rules.add(
          ChartRule.x(
            predicted.toDouble(),
            ink: colors.success.withValues(alpha: 0.8),
            dashed: false,
            strokeWidth: 2,
            label: 'Best $predicted',
          ),
        );
      }
    }

    final current = currentPosition;
    if (current != null && current >= minPos && current <= maxPos) {
      rules.add(
        ChartRule.x(
          current.toDouble(),
          ink: colors.accent.withValues(alpha: 0.4),
          dashed: false,
        ),
      );
      marks.add(
        ChartMark(
          Offset(current.toDouble(), minHfr),
          shape: ChartMarkShape.triangle,
          ink: colors.accent,
          radius: 5,
        ),
      );
    }

    // Blue for the coolest sample through orange for the warmest.
    final tempSpan = maxTemp - minTemp;
    for (final p in points) {
      final t = tempSpan < 0.1
          ? 0.5
          : ((p.temperatureCelsius - minTemp) / tempSpan).clamp(0.0, 1.0);
      final color = _temperatureColor(t);
      final at = Offset(p.focusPosition.toDouble(), p.hfr);
      marks
        ..add(ChartMark(at, ink: color, radius: 3.5))
        ..add(
          ChartMark(
            at,
            shape: ChartMarkShape.ring,
            ink: color.withValues(alpha: 0.55),
            radius: 4.2,
            strokeWidth: 1.2,
          ),
        );
    }

    return SkotiqChart(
      semanticLabel:
          'HFR against focuser position, ${points.length} samples colored '
          'by temperature',
      series: const <ChartSeries>[],
      rules: rules,
      marks: marks,
      readout: false,
      x: ChartAxis(
        min: minPos,
        max: maxPos,
        title: 'Focuser position',
        format: _positionLabel,
      ),
      y: ChartAxis(min: minHfr, max: maxHfr, title: 'HFR'),
    );
  }

  /// Map a normalized temperature value (0 = coldest sample, 1 = warmest) to
  /// a color ramp: cool blue → neutral → warm orange. We blend linearly in
  /// RGB; for the small color range used here that's perceptually adequate
  /// without introducing an HSL conversion. The result is consistent with
  /// what the existing desktop focus-model panel renders.
  static String _positionLabel(double value) => value.round().toString();

  static Color _temperatureColor(double t) {
    // Anchor colors: cool ~ #4F8BFF, mid ~ #B9A26A, warm ~ #FF8A3D.
    const cool = SciencePlotColors.temperatureCool;
    const mid = SciencePlotColors.temperatureMid;
    const warm = SciencePlotColors.temperatureWarm;
    if (t <= 0.5) {
      final f = t * 2;
      return Color.lerp(cool, mid, f) ?? mid;
    }
    final f = (t - 0.5) * 2;
    return Color.lerp(mid, warm, f) ?? warm;
  }

  static double _medianTemp(List<FocusHistoryPoint> ps) {
    final sorted = ps.map((p) => p.temperatureCelsius).toList()..sort();
    final n = sorted.length;
    final mid = n ~/ 2;
    if (n.isOdd) return sorted[mid];
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }
}

/// Compact legend strip describing the temperature color ramp. We draw the
/// gradient with a Container + LinearGradient because that's much simpler
/// than another CustomPainter for ~24 pixels of UI.
class _TemperatureLegend extends StatelessWidget {
  final List<FocusHistoryPoint> points;
  final SkotiqColors colors;

  const _TemperatureLegend({required this.points, required this.colors});

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) return const SizedBox.shrink();
    double minTemp = points.first.temperatureCelsius;
    double maxTemp = points.first.temperatureCelsius;
    for (final p in points) {
      if (p.temperatureCelsius < minTemp) minTemp = p.temperatureCelsius;
      if (p.temperatureCelsius > maxTemp) maxTemp = p.temperatureCelsius;
    }
    return Row(
      children: [
        Text('Cool ${minTemp.toStringAsFixed(1)}°',
            style: TextStyle(
                fontSize: SkotiqTypography.fontSize10,
                color: colors.textMuted)),
        const SizedBox(width: 6),
        Expanded(
          child: Container(
            height: 6,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(SkotiqTokens.radiusXs),
              gradient: const LinearGradient(colors: [
                SciencePlotColors.temperatureCool,
                SciencePlotColors.temperatureMid,
                SciencePlotColors.temperatureWarm,
              ]),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text('Warm ${maxTemp.toStringAsFixed(1)}°',
            style: TextStyle(
                fontSize: SkotiqTypography.fontSize10,
                color: colors.textMuted)),
      ],
    );
  }
}
