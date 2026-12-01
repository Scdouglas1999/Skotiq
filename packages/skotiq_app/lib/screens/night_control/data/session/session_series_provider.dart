// The session charts: HFR · stars, temperature · focus, and the cooler.
//
// Per-frame values come from the session's captured_images rows, so the
// charts cover the whole session even after a restart. The sensor line uses
// the camera poller's twelve-hour cooler history when there is one (a point
// a minute, from before the first frame), and the per-frame sensor reading
// otherwise. There is no ambient series: a weather device reports only its
// current value, so the chart leaves ambient out rather than invent a line.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart' show SeriesChartTone;

import '../../night_control_contracts.dart';
import 'session_events_provider.dart';
import '../../../../services/night_session/night_session_events.dart';
import '../../../../services/night_session/night_now.dart';
import '../../../../services/night_session/night_session_frames.dart';
import '../../night_format.dart';

/// The x range of the session charts: from the session start (or the first
/// frame) to now while the session runs, or to the last frame after it.
final nightSessionRangeProvider = Provider<({DateTime from, DateTime to})?>((
  ref,
) {
  final rows = ref.watch(nightSessionLightRowsProvider);
  final session = ref.watch(sessionStateProvider);
  final start = session.isActive ? session.startTime : null;
  final first = rows.isEmpty ? null : rows.first.capturedAt;
  // The night's frames stay on the chart when a later run of the same night
  // (the end-of-night darks) opens with its own start time: the earlier of
  // the two, not the session's alone, which cut every light frame off.
  final from = start == null
      ? first
      : (first != null && first.isBefore(start) ? first : start);
  if (from == null) return null;
  final to = session.isActive
      ? ref.watch(nightSessionNowProvider)
      : (rows.isEmpty ? from : rows.last.capturedAt);
  return (from: from, to: to.isBefore(from) ? from : to);
});

/// The spacing between two frames past which their chart line breaks:
/// four of the night's usual frame intervals, and never under 20 minutes, so
/// an autofocus run or a flip does not break it.
@visibleForTesting
Duration nightFrameGap(List<DateTime> times) {
  const floor = Duration(minutes: 20);
  if (times.length < 3) return floor;
  final steps = <int>[
    for (var i = 1; i < times.length; i++)
      times[i].difference(times[i - 1]).inMilliseconds,
  ]..sort();
  final usual = Duration(milliseconds: steps[steps.length ~/ 2] * 4);
  return usual > floor ? usual : floor;
}

/// HFR and star count per light frame, autofocus, flip and reject marks.
final nightFrameSeriesProvider = Provider<NightSeriesVm>((ref) {
  final rows = ref.watch(nightSessionLightRowsProvider);
  final range = ref.watch(nightSessionRangeProvider);
  final events = ref.watch(nightSessionEventsProvider);

  final hfr = <SeriesPoint>[];
  final stars = <SeriesPoint>[];
  final rejects = <SeriesMarker>[];
  final gap = nightFrameGap(rows.map((row) => row.capturedAt).toList());
  DateTime? previous;
  for (final row in rows) {
    // Hours without frames (a cloudy spell, the night's two runs) are a
    // break in the line, not a straight line drawn across them.
    if (previous != null && row.capturedAt.difference(previous) > gap) {
      hfr.add(SeriesPoint(previous, null));
      stars.add(SeriesPoint(previous, null));
    }
    previous = row.capturedAt;
    final accepted = row.isAccepted;
    hfr.add(SeriesPoint(row.capturedAt, row.hfr, accepted: accepted));
    stars.add(
      SeriesPoint(
        row.capturedAt,
        row.starCount?.toDouble(),
        accepted: accepted,
      ),
    );
    if (!accepted) {
      rejects.add(SeriesMarker(row.capturedAt, SeriesMarkerKind.reject));
    }
  }

  final markers = <SeriesMarker>[
    for (final marker in events.markers)
      if (marker.kind != SeriesMarkerKind.dither &&
          (range == null ||
              (!marker.t.isBefore(range.from) && !marker.t.isAfter(range.to))))
        marker,
    ...rejects,
  ]..sort((a, b) => a.t.compareTo(b.t));

  DbCapturedImage? lastWith(bool Function(DbCapturedImage row) has) {
    for (var i = rows.length - 1; i >= 0; i--) {
      if (rows[i].isAccepted && has(rows[i])) return rows[i];
    }
    return null;
  }

  final lastHfr = lastWith((row) => row.hfr != null)?.hfr;
  final lastStars = lastWith((row) => row.starCount != null)?.starCount;
  double? minHfr;
  for (final row in rows) {
    final value = row.hfr;
    if (!row.isAccepted || value == null) continue;
    if (minHfr == null || value < minHfr) minHfr = value;
  }

  return NightSeriesVm(
    lines: <SeriesLineVm>[
      SeriesLineVm(
        id: NightSeriesId.hfr,
        points: hfr,
        tone: SeriesChartTone.primary,
      ),
      SeriesLineVm(
        id: NightSeriesId.stars,
        points: stars,
        tone: SeriesChartTone.secondary,
        secondaryAxis: true,
      ),
    ],
    markers: markers,
    from: range?.from,
    to: range?.to,
    legend: <MetricVm>[
      if (lastHfr != null)
        MetricVm(
          label: const NightText('nightSessionHfr'),
          value: nightFixed(lastHfr, 2),
        ),
      if (minHfr != null)
        MetricVm(
          label: const NightText('nightSessionHfrMin'),
          value: nightFixed(minHfr, 2),
        ),
      if (lastStars != null)
        MetricVm(
          label: const NightText('nightSessionStars'),
          value: '$lastStars',
        ),
    ],
    sampleCount: rows.isEmpty ? null : rows.length,
  );
});

/// Focuser temperature, focuser position (stepped) and sensor temperature
/// over the session, with the session's autofocus runs as marks. The chart
/// draws position and one temperature in separate bands (the focuser's
/// probe, which follows the air the optics sit in, or the sensor when there
/// is no probe); see [nightLastFocusShift] for what the last run changed.
final nightTemperatureSeriesProvider = Provider<NightSeriesVm>((ref) {
  final rows = ref.watch(nightSessionLightRowsProvider);
  final range = ref.watch(nightSessionRangeProvider);
  final cooler = ref.watch(temperatureLongHistoryProvider);
  final autofocus = ref.watch(
    nightSessionEventsProvider.select((events) => events.autofocusRuns),
  );

  final focuserTemp = <SeriesPoint>[
    for (final row in rows) SeriesPoint(row.capturedAt, row.focuserTemp),
  ];
  final position = <SeriesPoint>[
    for (final row in rows)
      SeriesPoint(row.capturedAt, row.focuserPosition?.toDouble()),
  ];
  final coolerInRange = <TemperaturePoint>[
    for (final point in cooler)
      if (range != null &&
          !point.time.isBefore(range.from) &&
          !point.time.isAfter(range.to))
        point,
  ];
  final sensor = coolerInRange.isNotEmpty
      ? <SeriesPoint>[
          for (final point in coolerInRange)
            SeriesPoint(point.time, point.temperature),
        ]
      : <SeriesPoint>[
          for (final row in rows) SeriesPoint(row.capturedAt, row.sensorTemp),
        ];

  double? latest(List<SeriesPoint> points) {
    for (var i = points.length - 1; i >= 0; i--) {
      final y = points[i].y;
      if (y != null) return y;
    }
    return null;
  }

  final lastFocuserTemp = latest(focuserTemp);
  final lastPosition = latest(position);
  final lastSensor = latest(sensor);

  return NightSeriesVm(
    lines: <SeriesLineVm>[
      SeriesLineVm(
        id: NightSeriesId.focuserTemp,
        points: focuserTemp,
        tone: SeriesChartTone.muted,
      ),
      SeriesLineVm(
        id: NightSeriesId.focuserPosition,
        points: position,
        tone: SeriesChartTone.primary,
        secondaryAxis: true,
        stepped: true,
      ),
      SeriesLineVm(
        id: NightSeriesId.sensorTemp,
        points: sensor,
        tone: SeriesChartTone.secondary,
        dashed: true,
      ),
    ],
    markers: <SeriesMarker>[
      for (final run in autofocus)
        if (range == null ||
            (!run.at.isBefore(range.from) && !run.at.isAfter(range.to)))
          SeriesMarker(run.at, SeriesMarkerKind.autofocus),
    ],
    from: range?.from,
    to: range?.to,
    legend: <MetricVm>[
      if (lastFocuserTemp != null)
        MetricVm(
          label: const NightText('nightSessionFocuserTemp'),
          value: nightCelsius(lastFocuserTemp),
        ),
      if (lastPosition != null)
        MetricVm(
          label: const NightText('nightSessionFocuserPosition'),
          value: nightGrouped(lastPosition.round()),
        ),
      if (lastSensor != null)
        MetricVm(
          label: const NightText('nightSessionSensorTemp'),
          value: nightCelsius(lastSensor),
        ),
    ],
    sampleCount: rows.isEmpty ? null : rows.length,
  );
});

/// The Camera tab's cooler graph: up to twelve hours of sensor readings, one
/// a minute. [NightSeriesVm.from] is the oldest reading, for "since 19:20".
/// The legend carries the latest setpoint and cooler power when the camera
/// reported them.
final nightCoolerHistoryProvider = Provider<NightSeriesVm>((ref) {
  final history = ref.watch(temperatureLongHistoryProvider);
  if (history.isEmpty) {
    return const NightSeriesVm(
      lines: <SeriesLineVm>[
        SeriesLineVm(
          id: NightSeriesId.sensorTemp,
          points: <SeriesPoint>[],
          tone: SeriesChartTone.secondary,
        ),
      ],
    );
  }
  final last = history.last;
  // A setpoint with the cooler off reads as cooling that is failing. A
  // camera that cannot read its cooler back says neither on nor off.
  final coolerOn = ref.watch(cameraStateProvider.select((s) => s.coolerOn));
  return NightSeriesVm(
    lines: <SeriesLineVm>[
      SeriesLineVm(
        id: NightSeriesId.sensorTemp,
        points: <SeriesPoint>[
          for (final point in history)
            SeriesPoint(point.time, point.temperature),
        ],
        tone: SeriesChartTone.secondary,
      ),
    ],
    from: history.first.time,
    to: last.time,
    legend: <MetricVm>[
      MetricVm(
        label: const NightText('nightSessionSensorTemp'),
        value: nightCelsius(last.temperature),
      ),
      if (last.targetTemp != null && coolerOn == true)
        MetricVm(
          label: const NightText('nightSessionSetpoint'),
          value: nightCelsius(last.targetTemp!),
        ),
      if (coolerOn == false)
        const MetricVm(label: NightText('nightSessionCoolerOff')),
      if (last.coolerPower != null)
        MetricVm(
          label: const NightText('nightSessionCoolerPower'),
          value: '${last.coolerPower!.round()}%',
        ),
    ],
    sampleCount: history.length,
  );
});

/// What the latest autofocus run on a temperature · focus chart changed.
@immutable
class NightFocusShift {
  const NightFocusShift({required this.at, this.steps, this.tempSince});

  final DateTime at;

  /// The focuser's move: the first position read after the run less the
  /// last one before it. Null until a frame on each side has a position.
  final int? steps;

  /// The newest temperature less the one read at the run (the last reading
  /// at or before it, else the first after). Null without readings.
  final double? tempSince;
}

/// The latest autofocus mark on [vm] and what it changed, or null when the
/// session has no autofocus run. [temperature] picks the line the change in
/// temperature is read from.
NightFocusShift? nightLastFocusShift(
  NightSeriesVm vm, {
  NightSeriesId temperature = NightSeriesId.focuserTemp,
}) {
  DateTime? at;
  for (final marker in vm.markers) {
    if (marker.kind != SeriesMarkerKind.autofocus) continue;
    if (at == null || marker.t.isAfter(at)) at = marker.t;
  }
  if (at == null) return null;

  List<SeriesPoint> pointsOf(NightSeriesId id) {
    for (final line in vm.lines) {
      if (line.id == id) {
        return <SeriesPoint>[
          for (final p in line.points)
            if (p.y != null && p.y!.isFinite) p,
        ];
      }
    }
    return const <SeriesPoint>[];
  }

  SeriesPoint? lastBefore(List<SeriesPoint> points, DateTime t) {
    SeriesPoint? found;
    for (final p in points) {
      if (p.t.isAfter(t)) break;
      found = p;
    }
    return found;
  }

  SeriesPoint? firstAfter(List<SeriesPoint> points, DateTime t) {
    for (final p in points) {
      if (p.t.isAfter(t)) return p;
    }
    return null;
  }

  final position = pointsOf(NightSeriesId.focuserPosition);
  final before = lastBefore(position, at);
  final after = firstAfter(position, at);
  final steps =
      before == null || after == null ? null : (after.y! - before.y!).round();

  final temps = pointsOf(temperature);
  final atRun = lastBefore(temps, at) ?? firstAfter(temps, at);
  final tempSince =
      atRun == null || temps.isEmpty ? null : temps.last.y! - atRun.y!;

  return NightFocusShift(at: at, steps: steps, tempSince: tempSince);
}
