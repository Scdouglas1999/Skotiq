import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart' show PlanningNight, planningNight;
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_ui/skotiq_ui.dart';

import 'adaptive_chart_container.dart';

class AltitudeChart extends ConsumerStatefulWidget {
  final double raHours;
  final double decDegrees;
  final String? targetName;

  /// Test seam for now. Production reads the true instant through
  /// `clockProvider` ([ClockInstant.instant], not the operator's display
  /// zone, which would skew the rise/transit/set math).
  final DateTime Function()? nowOverride;

  /// The Framing column's form: no title or Alt/Airmass chips (the section
  /// above already reads them out), a shorter plot, and rise/transit/set as
  /// one row of readouts instead of chips.
  final bool compact;

  const AltitudeChart({
    super.key,
    required this.raHours,
    required this.decDegrees,
    this.targetName,
    this.nowOverride,
    this.compact = false,
  });

  @override
  ConsumerState<AltitudeChart> createState() => _AltitudeChartState();
}

class _AltitudeChartState extends ConsumerState<AltitudeChart> {
  DateTime _now() =>
      widget.nowOverride?.call() ?? ref.read(clockProvider).instant;

  List<Offset> _altitudeData = [];

  /// The site's altitude floor in the direction the target stands at each
  /// plotted time.
  List<Offset> _floorData = [];
  List<Offset> _airmassData = [];

  /// The night the Planner ranks and the sequence builder schedules; null
  /// under midnight sun or with no site.
  PlanningNight? _night;
  ObjectVisibility? _visibility;
  DateTime _startTime = DateTime.now();
  DateTime _endTime = DateTime.now();

  /// The target's altitude right now, or null when it is NOT KNOWN — no
  /// observing site is configured, so there is no basis for an altitude at all.
  ///
  /// Deliberately nullable rather than a `0` sentinel. As a plain double it
  /// stayed at its `0` initial value whenever [_calculateData] bailed out for a
  /// missing site, and the chip below rendered a hard red "Alt: 0.0°" — a
  /// specific claim that the target is on the horizon — immediately above the
  /// "Set location in Settings" panel that admits the app has no location.
  double? _currentAltitude;

  /// The clock every HH:MM face in this widget renders through. Assigned from
  /// [clockProvider] at the top of [build]; see the note there.
  Clock _clock = const SystemClock();
  double _currentAirmass = 0;
  bool _showAirmass = false;

  /// Wall clock for the present-tense readouts.
  ///
  /// [_calculateData] runs on mount and on a ra/dec (or settings) change only,
  /// so without a tick the chips labeled "Alt:" and "Airmass:" — present
  /// tense, no timestamp — keep stating whatever the sky looked like when the
  /// card first built.
  ///
  /// Only the "now" quantities are recomputed on the tick. The night curve and
  /// the twilight window are properties of the night, not of the minute, so
  /// re-solving them on every candidate card every minute would be wasted work.
  Timer? _nowTicker;

  @override
  void initState() {
    super.initState();
    _calculateData();
    // One minute: the fastest a target's altitude moves is ~0.25°/min at the
    // horizon, so the 0.1° the chip prints can never be more than a rounding
    // step behind.
    _nowTicker = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _refreshCurrentPosition(),
    );
  }

  @override
  void dispose() {
    _nowTicker?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(AltitudeChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.raHours != widget.raHours ||
        oldWidget.decDegrees != widget.decDegrees) {
      _calculateData();
    }
  }

  /// Re-solve the target's altitude/airmass for the current instant.
  void _refreshCurrentPosition() {
    if (!mounted) return;
    final settings = ref.read(appSettingsProvider).valueOrNull;
    if (settings == null) return;

    final lat = settings.latitude;
    final lon = settings.longitude;
    // No observing site: the chips already say an em dash and there is nothing to
    // refresh them to.
    if (!settings.hasObserverLocation) return;

    final now = _now();
    // Left open past the end of the night's dark, the planners have moved on
    // to the coming night: redo the whole solve so the chart follows them.
    if (now.isAfter(_night?.end ?? _endTime)) {
      _calculateData();
      return;
    }

    final (alt, _) = AstronomyCalculations.objectAltAz(
      raDeg: widget.raHours * 15.0,
      decDeg: widget.decDegrees,
      dt: now,
      latitudeDeg: lat,
      longitudeDeg: lon,
    );
    setState(() {
      _currentAltitude = alt;
      _currentAirmass = alt > 0 ? AstronomyCalculations.airmass(alt) : 0;
    });
  }

  void _calculateData() {
    final settingsAsync = ref.read(appSettingsProvider);
    final settings = settingsAsync.valueOrNull;
    if (settings == null) return;

    final lat = settings.latitude;
    final lon = settings.longitude;

    if (!settings.hasObserverLocation) {
      setState(() {
        _altitudeData = [];
        _floorData = [];
        _airmassData = [];
        // No site => no altitude. Clear it rather than leaving a stale (or
        // initial-zero) value that the chip would present as fact.
        _currentAltitude = null;
        _currentAirmass = 0;
        _visibility = null;
        _night = null;
      });
      return;
    }

    final now = _now();
    final raDeg = widget.raHours * 15.0;
    final decDeg = widget.decDegrees;

    // The planners' own night. Read through the shared provider, a planner
    // full of candidate cards solves it once rather than once per card.
    final night = _night = widget.nowOverride == null
        ? ref.read(tonightDarkWindowProvider)
        : planningNight(now: now, latitudeDeg: lat, longitudeDeg: lon);
    final sunset = night?.twilight.sunset;
    final sunrise = night?.twilight.sunrise;
    if (sunset != null && sunrise != null) {
      _startTime = sunset.subtract(const Duration(hours: 1));
      _endTime = sunrise.add(const Duration(hours: 1));
    } else if (night != null) {
      // Polar night: the planners' clock window.
      _startTime = night.start.subtract(const Duration(hours: 1));
      _endTime = night.end.add(const Duration(hours: 1));
    } else {
      // Midnight sun: no night to plot, so the next twelve hours.
      _startTime = now.subtract(const Duration(hours: 2));
      _endTime = now.add(const Duration(hours: 10));
    }

    // Calculate visibility info for the night this chart is PLOTTING.
    //
    // `date` selects a noon-to-noon search window, so passing the raw `now`
    // described a different night than the curve above whenever the clock was
    // on the other side of local noon from the plotted window — and the
    // planner scorer anchors on `nightDateOf` of its own night. One card then
    // printed the warning's rise time and this footer's rise time a sidereal
    // day apart for the same event. Anchoring both on the same rule makes that
    // structurally impossible.
    final plottedNightMid = _startTime.add(
      Duration(
        milliseconds: _endTime.difference(_startTime).inMilliseconds ~/ 2,
      ),
    );
    _visibility = AstronomyCalculations.calculateObjectVisibility(
      raDeg: raDeg,
      decDeg: decDeg,
      date: AstronomyCalculations.nightDateOf(
        plottedNightMid,
        longitudeDeg: lon,
      ),
      latitudeDeg: lat,
      longitudeDeg: lon,
      minAltitude: 0,
    );

    // Calculate altitude at 10-minute intervals
    final altitudePoints = <Offset>[];
    final floorPoints = <Offset>[];
    final floor = ref.read(altitudeFloorProvider);
    final airmassPoints = <Offset>[];
    var time = _startTime;
    const interval = Duration(minutes: 10);

    while (time.isBefore(_endTime) || time.isAtSameMomentAs(_endTime)) {
      final x = time.difference(_startTime).inMinutes.toDouble();
      final (alt, az) = AstronomyCalculations.objectAltAz(
        raDeg: raDeg,
        decDeg: decDeg,
        dt: time,
        latitudeDeg: lat,
        longitudeDeg: lon,
      );

      altitudePoints.add(Offset(x, alt.clamp(-10, 90)));
      floorPoints.add(Offset(x, floor.atAzimuth(az).clamp(-10, 90)));

      // Calculate airmass (only meaningful above horizon)
      if (alt > 0) {
        final airmass = AstronomyCalculations.airmass(alt);
        airmassPoints.add(Offset(x, airmass.clamp(1, 5)));
      }

      time = time.add(interval);
    }

    final (currentAlt, _) = AstronomyCalculations.objectAltAz(
      raDeg: raDeg,
      decDeg: decDeg,
      dt: now,
      latitudeDeg: lat,
      longitudeDeg: lon,
    );
    _currentAltitude = currentAlt;
    _currentAirmass =
        currentAlt > 0 ? AstronomyCalculations.airmass(currentAlt) : 0;

    setState(() {
      _altitudeData = altitudePoints;
      _floorData = floorPoints;
      _airmassData = airmassPoints;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = SkotiqColors.of(context);

    // Recompute when location settings resolve after this widget mounts,
    // otherwise the chart stays stuck on the "Set location" warning.
    ref.listen(appSettingsProvider, (prev, next) {
      if (next.hasValue) _calculateData();
    });
    ref.listen(altitudeFloorProvider, (prev, next) => _calculateData());

    // Captured here, in build, rather than read inside the formatter: the axis
    // and tooltip label callbacks run during the chart's layout, where
    // `ref.watch` is illegal, and `ref.read` would leave the faces on whatever
    // clock existed before `appSettingsProvider` resolved — i.e. host-local
    // forever, which is the defect this replaced.
    _clock = ref.watch(clockProvider);

    if (widget.compact) return _buildCompact(colors);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.trendingUp, size: 14, color: colors.textMuted),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'Altitude',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkotiqTypography.eyebrow
                    .copyWith(color: colors.textPrimary),
              ),
            ),
            const Spacer(),
            Semantics(
              checked: _showAirmass,
              enabled: true,
              child: GestureDetector(
                onTap: () => setState(() => _showAirmass = !_showAirmass),
                child: Row(
                  children: [
                    Icon(
                      _showAirmass ? LucideIcons.checkSquare : SkotiqIcons.stop,
                      size: 12,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Airmass',
                      style: SkotiqTypography.caption
                          .copyWith(color: colors.textMuted),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _buildCurrentValues(colors),
        const SizedBox(height: 8),
        if (_altitudeData.isEmpty)
          _buildNoLocationWarning(colors)
        else
          _buildChart(colors),
        const SizedBox(height: 8),
        if (_visibility != null) _buildVisibilityInfo(colors),
      ],
    );
  }

  /// [AltitudeChart.compact]: a quiet caption row with the airmass toggle,
  /// the plot, then rise / transit / set as readouts.
  Widget _buildCompact(SkotiqColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                _showAirmass ? 'AIRMASS TONIGHT' : 'ALTITUDE TONIGHT',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SkotiqTypography.readoutLabel
                    .copyWith(color: colors.textMuted),
              ),
            ),
            _airmassToggle(colors),
          ],
        ),
        const SizedBox(height: SkotiqTokens.spaceXs),
        if (_altitudeData.isEmpty)
          _buildNoLocationWarning(colors, height: 96)
        else
          _buildChart(colors, preferredHeight: 112),
        if (_visibility != null) ...[
          const SizedBox(height: SkotiqTokens.spaceSm),
          _buildVisibilityGrid(colors),
        ],
      ],
    );
  }

  Widget _airmassToggle(SkotiqColors colors) {
    return Semantics(
      button: true,
      toggled: _showAirmass,
      label: 'Show airmass',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => setState(() => _showAirmass = !_showAirmass),
        borderRadius: SkotiqTokens.borderRadiusXs,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SkotiqTokens.spaceXs,
            vertical: 2,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _showAirmass ? LucideIcons.checkSquare : LucideIcons.square,
                size: SkotiqTokens.iconXs,
                color: _showAirmass ? colors.primary : colors.textMuted,
              ),
              const SizedBox(width: SkotiqTokens.spaceXs),
              Text(
                'Airmass',
                style: SkotiqTypography.captionSm.copyWith(
                  color: _showAirmass ? colors.textPrimary : colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Rise / Transit / Set / Transit alt as one row of readouts.
  Widget _buildVisibilityGrid(SkotiqColors colors) {
    final v = _visibility!;
    if (v.riseTime == null && v.transitTime == null && v.setTime == null) {
      final circumpolar = v.transitAltitude != null && v.transitAltitude! > 0;
      return Text(
        circumpolar
            ? 'Circumpolar - always visible'
            : 'Never rises at this location',
        style: SkotiqTypography.captionSm.copyWith(
          color: circumpolar ? colors.success : colors.error,
        ),
      );
    }
    return Tooltip(
      // Same wording as the full chart's chip: this is the altitude at
      // culmination, whenever that falls, not the best altitude in the dark.
      message: 'Transit alt is the altitude at culmination, whenever that '
          'falls - including in daylight.',
      child: MetricGrid(
        columns: 4,
        semanticLabel: 'Visibility tonight',
        items: [
          MetricGridItem(
            label: 'Rise',
            value: v.riseTime == null ? null : _clock.hm(v.riseTime!),
          ),
          MetricGridItem(
            label: 'Transit',
            value: v.transitTime == null ? null : _clock.hm(v.transitTime!),
          ),
          MetricGridItem(
            label: 'Set',
            value: v.setTime == null ? null : _clock.hm(v.setTime!),
          ),
          MetricGridItem(
            label: 'Transit alt',
            value: v.transitAltitude == null
                ? null
                : '${v.transitAltitude!.toStringAsFixed(0)}°',
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentValues(SkotiqColors colors) {
    final altitude = _currentAltitude;
    // Unknown altitude: show the same em dash the Coordinates card uses, with no
    // severity coloring. A red "0.0°" here read as "your target is on the
    // horizon", which the app cannot know without an observing site.
    // Wrap, not Row: these chips size to their own content, so in a narrow
    // framing rail (or a phone in landscape) a fixed Row had no way to yield and
    // overflowed by ~5 px. Wrapping to a second line costs nothing here and
    // cannot clip, whereas ellipsizing a value chip would hide the number that
    // is the entire point of it.
    if (altitude == null) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _buildValueChip(colors, 'Alt', kReadoutUnknown, colors.textMuted),
          _buildValueChip(colors, 'Airmass', kReadoutUnknown, colors.textMuted),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _buildValueChip(
          colors,
          'Alt',
          '${altitude.toStringAsFixed(1)}°',
          altitude > 30
              ? colors.success
              : altitude > 0
                  ? colors.warning
                  : colors.error,
        ),
        if (altitude > 0)
          _buildValueChip(
            colors,
            'Airmass',
            _currentAirmass.toStringAsFixed(2),
            _currentAirmass < 1.5
                ? colors.success
                : _currentAirmass < 2.0
                    ? colors.warning
                    : colors.error,
          ),
      ],
    );
  }

  Widget _buildValueChip(
      SkotiqColors colors, String label, String value, Color valueColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.well,
        borderRadius: SkotiqTokens.borderRadiusXs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label: ',
            style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
          ),
          Text(
            value,
            style: SkotiqTypography.caption
                .copyWith(color: valueColor, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildNoLocationWarning(SkotiqColors colors, {double height = 120}) {
    return AdaptiveChartContainer.fixed(
      height: height,
      child: Container(
        decoration: BoxDecoration(
          color: colors.well,
          borderRadius: SkotiqTokens.borderRadiusLg,
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(SkotiqIcons.location, size: 24, color: colors.textMuted),
              const SizedBox(height: 8),
              Text(
                'Set location in Settings',
                style:
                    SkotiqTypography.caption.copyWith(color: colors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The hour-label step for a plot [width] px wide: each HH:MM label needs
  /// about [_minLabelSpacing] px, so a narrow column labels every 3, 4 or 6
  /// hours instead of printing two-hourly labels on top of each other.
  static const double _minLabelSpacing = 44;

  static double _timeLabelInterval(double width, double totalMinutes) {
    for (final minutes in const [120.0, 180.0, 240.0, 360.0]) {
      final labels = totalMinutes / minutes;
      if (labels <= 0 || width / labels >= _minLabelSpacing) return minutes;
    }
    return 480;
  }

  Widget _buildChart(SkotiqColors colors, {double preferredHeight = 140}) {
    final now = _now();
    final nowX = now.difference(_startTime).inMinutes.toDouble();
    final totalMinutes = _endTime.difference(_startTime).inMinutes.toDouble();

    return AdaptiveChartContainer(
      preferredHeight: preferredHeight,
      child: LayoutBuilder(
        builder: (context, constraints) => _lineChart(
          colors,
          nowX: nowX,
          totalMinutes: totalMinutes,
          // The left axis reserves 28 px of the width.
          labelInterval: _timeLabelInterval(
            constraints.maxWidth - 28,
            totalMinutes,
          ),
        ),
      ),
    );
  }

  String _timeAt(double minutes) =>
      _clock.hm(_startTime.add(Duration(minutes: minutes.round())));

  Widget _lineChart(
    SkotiqColors colors, {
    required double nowX,
    required double totalMinutes,
    required double labelInterval,
  }) {
    final darkInk = colors.textMuted.withValues(alpha: 0.5);
    double darkX(DateTime time) =>
        time.difference(_startTime).inMinutes.toDouble().clamp(0, totalMinutes);
    return SkotiqChart(
      semanticLabel: _showAirmass
          ? 'Airmass tonight'
          : 'Altitude tonight with the site altitude floor',
      // Altitude and the floor are two lines; airmass is one.
      legend: !_showAirmass && _floorData.isNotEmpty,
      series: <ChartSeries>[
        if (!_showAirmass)
          ChartSeries(
            points: _altitudeData,
            label: 'Alt',
            ink: colors.primary,
            strokeWidth: 2,
            filled: true,
          ),
        // The site's altitude floor where the target stands at each time:
        // the line the operator reads as "below this I cannot image".
        if (!_showAirmass && _floorData.isNotEmpty)
          ChartSeries(
            points: _floorData,
            label: 'Floor',
            ink: colors.warning.withValues(alpha: 0.5),
            strokeWidth: 1,
            dashed: true,
          ),
        if (_showAirmass && _airmassData.isNotEmpty)
          ChartSeries(
            points: _airmassData,
            label: 'Airmass',
            ink: colors.warning,
            strokeWidth: 2,
          ),
      ],
      rules: <ChartRule>[
        // Current time indicator, ONLY when now falls inside the plotted
        // night. Clamped to the edge it would pin a "Now" line at an altitude
        // the target reaches hours later, contradicting the "Alt:" readout.
        if (nowX >= 0 && nowX <= totalMinutes)
          ChartRule.x(nowX, ink: colors.error, label: 'Now'),
        // The dark window the planners rank in.
        if (_night case final night?) ...[
          ChartRule.x(darkX(night.start), ink: darkInk),
          ChartRule.x(darkX(night.end), ink: darkInk),
        ],
        if (!_showAirmass)
          ChartRule.y(
            0,
            ink: colors.error.withValues(alpha: 0.5),
            dashed: false,
          ),
      ],
      x: ChartAxis(
        min: 0,
        max: totalMinutes,
        ticks: <double>[
          for (var m = 0.0; m <= totalMinutes; m += labelInterval) m,
        ],
        format: _timeAt,
      ),
      y: _showAirmass
          ? const ChartAxis(min: 1, max: 5, ticks: <double>[1, 2, 3, 4])
          : const ChartAxis(
              min: -10,
              max: 90,
              ticks: <double>[0, 30, 60, 90],
              unit: '°',
            ),
    );
  }

  Widget _buildVisibilityInfo(SkotiqColors colors) {
    final items = <Widget>[];

    if (_visibility!.riseTime != null) {
      items.add(_buildTimeChip(
        colors,
        'Rise',
        _clock.hm(_visibility!.riseTime!),
        SkotiqIcons.sunrise,
      ));
    }

    if (_visibility!.transitTime != null) {
      items.add(_buildTimeChip(
        colors,
        'Transit',
        _clock.hm(_visibility!.transitTime!),
        SkotiqIcons.arrowUp,
      ));
    }

    if (_visibility!.setTime != null) {
      items.add(_buildTimeChip(
        colors,
        'Set',
        _clock.hm(_visibility!.setTime!),
        SkotiqIcons.sunset,
      ));
    }

    if (_visibility!.transitAltitude != null) {
      // Named "Transit alt", not "Max Alt": this is the altitude at
      // culmination, which happens whenever it happens - often in daylight.
      // The planner cards' "Peak" chip is a different quantity (the highest
      // altitude while the sky is actually dark), and calling this one "Max
      // Alt" made two correct numbers look like a contradiction.
      items.add(_buildTimeChip(
        colors,
        'Transit alt',
        '${_visibility!.transitAltitude!.toStringAsFixed(1)}°',
        SkotiqIcons.chevronUp,
        tooltip: 'Altitude at transit (culmination), whenever that falls - '
            'including in daylight. The planner\'s "Peak in dark" chip is the '
            'highest altitude while the sky is astronomically dark tonight.',
      ));
    }

    if (items.isEmpty) {
      // Check if circumpolar or never rises
      if (_visibility!.transitAltitude != null &&
          _visibility!.transitAltitude! > 0) {
        return Text(
          'Circumpolar - always visible',
          style: SkotiqTypography.caption.copyWith(color: colors.success),
        );
      } else {
        return Text(
          'Never rises at this location',
          style: SkotiqTypography.caption.copyWith(color: colors.error),
        );
      }
    }

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: items,
    );
  }

  Widget _buildTimeChip(
    SkotiqColors colors,
    String label,
    String value,
    IconData icon, {
    String? tooltip,
  }) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: colors.well,
        borderRadius: SkotiqTokens.borderRadiusXs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: colors.textMuted),
          const SizedBox(width: 4),
          Text(
            '$label: ',
            style: SkotiqTypography.caption.copyWith(color: colors.textMuted),
          ),
          Text(
            value,
            style: SkotiqTypography.caption.copyWith(
                color: colors.textPrimary, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
    if (tooltip == null) return chip;
    return Tooltip(message: tooltip, child: chip);
  }
}
