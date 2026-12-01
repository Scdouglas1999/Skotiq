import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_astro/format.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import '../../../../widgets/adaptive_chart_container.dart';

/// Region-detail growth card: plots the region's cumulative integration HOURS
/// against the nights folded into it — the "your sky keeps getting deeper"
/// curve. Fed the native [AtlasGrowthCurve] (one point per fold night,
/// chronological), it renders the deepening line that the prior static stat
/// strip only summarized as a single number.
///
/// X axis is the night index (0..n-1) relabeled to calendar dates so a
/// single-night region still plots cleanly; Y axis is cumulative integration
/// hours. An empty / single-night curve renders an inviting placeholder rather
/// than a degenerate one-dot chart.
class AtlasGrowthCurvePanel extends StatelessWidget {
  final AtlasGrowthCurve curve;

  const AtlasGrowthCurvePanel({super.key, required this.curve});

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);
    final points = curve.points;

    if (points.length < 2) {
      return _placeholder();
    }

    final spots = [
      for (var i = 0; i < points.length; i++)
        Offset(i.toDouble(), points[i].cumulativeSeconds / 3600.0),
    ];
    final maxHours = spots.map((s) => s.dy).reduce((a, b) => a > b ? a : b);
    final yMax = maxHours <= 0 ? 1.0 : maxHours * 1.15;
    final lastN = points.length - 1;
    final step = _axisInterval(points.length);

    String dateAt(double value) {
      final i = value.round();
      return i < 0 || i >= points.length ? '' : _shortLabel(points[i]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          title: 'Deepening over time',
          subtitle:
              '${DurationFormat.decimalHours(curve.totalSeconds)} integrated across '
              '${points.length} nights',
        ),
        const SizedBox(height: SkotiqTokens.spaceSm),
        SkotiqPanel(
          padding: SkotiqTokens.cardPadding,
          child: AdaptiveChartContainer(
            preferredHeight: 170,
            // The series hue is a name; the chart re-expresses it on the red
            // channel in red night.
            child: SkotiqChart(
              semanticLabel: 'Cumulative integration hours across '
                  '${points.length} nights',
              series: <ChartSeries>[
                ChartSeries(
                  points: spots,
                  label: 'Total',
                  color: SkotiqChartColors.seriesBlue,
                  strokeWidth: 2.5,
                  filled: true,
                ),
              ],
              marks: <ChartMark>[
                for (final spot in spots)
                  ChartMark(
                    spot,
                    color: SkotiqChartColors.seriesBlue,
                    radius: 3.5,
                  ),
              ],
              rules: const <ChartRule>[],
              x: ChartAxis(
                min: 0,
                max: lastN.toDouble(),
                ticks: <double>[for (var i = 0.0; i <= lastN; i += step) i],
                format: dateAt,
              ),
              y: ChartAxis(
                min: 0,
                max: yMax,
                ticks: <double>[for (var i = 0; i <= 4; i++) yMax * i / 4],
                format: _hoursLabel,
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String _hoursLabel(double value) =>
      '${value.toStringAsFixed(value >= 10 ? 0 : 1)}h';

  Widget _placeholder() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionTitle(title: 'Deepening over time'),
        const SizedBox(height: SkotiqTokens.spaceSm),
        SkotiqPanel(
          padding: SkotiqTokens.cardPadding,
          // A FIXED chart-sized box clipped this copy: the icon, a wrapped
          // title and a three-line body need more than 170px once the empty
          // state is narrowed to its 360px column, so the card rendered the
          // overflow stripe. Keep 170 as the FLOOR (so the card still holds
          // the chart's place in the scroll) and let the words have their
          // height.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 170),
            child: const EmptyState.compact(
              icon: LucideIcons.trendingUp,
              title: 'Image this region again to see it deepen',
              body: 'The growth curve plots cumulative integration once you '
                  'fold a second night here.',
            ),
          ),
        ),
      ],
    );
  }

  static String _shortLabel(AtlasGrowthPoint point) {
    final date = point.date;
    if (date == null) {
      final label = point.label.trim();
      return label.length > 8 ? label.substring(0, 8) : label;
    }
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final m = months[(date.month - 1).clamp(0, 11)];
    return '$m ${date.day}';
  }

  /// Keep <= ~5 labels on the bottom axis.
  static double _axisInterval(int count) {
    if (count <= 5) return 1;
    return (count / 5).ceilToDouble();
  }
}
