import 'package:flutter/widgets.dart';
import 'package:skotiq_core/models.dart';

/// Identity for one arrow of the jog pad. The arrows carry an explicit key
/// rather than relying on their glyph or letter, which other controls share.
ValueKey<String> mountJogButtonKey(String direction) =>
    ValueKey<String>('mountJog.$direction');

/// Identity for the veil drawn over the pad when it cannot move the mount.
/// A dimmed icon color alone is indistinguishable from the enabled state on
/// the dark theme.
const ValueKey<String> mountJogDisabledVeilKey = ValueKey<String>(
  'mountJog.disabledVeil',
);

/// Identity for the Move rate dropdown.
const ValueKey<String> mountJogRateKey = ValueKey<String>('mountJog.rate');

/// The sidereal rate in degrees per second (15.041"/s). Move rates are quoted
/// as multiples of it because that is the language every mount handset, NINA
/// and SGP use ("4×", "64×").
const double kSiderealDegPerSec = 0.00417807;

/// The steps offered when the driver reports no move rates: guide, center,
/// find, and two slew speeds.
const List<double> kMountJogFallbackMultiples = <double>[0.5, 4, 16, 64, 256];

/// The steps offered inside a range of speeds the driver reports, as far as
/// the range reaches.
const List<double> kMountJogRangeMultiples = <double>[
  0.5,
  1,
  2,
  4,
  8,
  16,
  32,
  64,
  128,
  256,
  512,
  720,
  1000,
  1500,
];

/// The rate the pad starts on, as a multiple of sidereal: a centering speed.
const double kMountJogDefaultMultiple = 4;

/// How long a single guide pulse lasts in the [MountJogMode.pulse] fallback,
/// unless the mount's pulse range does not allow it.
const int kMountJogPulseMs = 500;

/// A held jog is stopped unconditionally after this long. A MoveAxis that never
/// receives its matching stop drives the mount into the pier, so a dropped
/// pointer-up (a crashed frame, a widget torn down mid-press) must not leave the
/// axis running.
const Duration kMountJogMaxHold = Duration(seconds: 30);

/// What the arrow pad will actually do, decided from what the driver says it
/// can do rather than assumed.
enum MountJogMode {
  /// The driver advertises MoveAxis: hold to slew at the selected rate, release
  /// to stop.
  slew,

  /// No MoveAxis, but the mount can pulse-guide. Holding repeats guide pulses,
  /// and the pad says so: one guide pulse moves a few arcseconds.
  pulse,

  /// Neither is available: the pad is disabled and explains why.
  unavailable,
}

/// One entry of the Move rate dropdown.
class MountJogRate {
  const MountJogRate({
    required this.key,
    required this.label,
    required this.degPerSec,
    this.detail,
    this.multiple,
    this.index,
  });

  /// Stable identity in the dropdown.
  final String key;

  /// What the dropdown shows: `16×`, `Max` or the driver's own name.
  final String label;

  /// The speed beside the label (`0.067°/s`), when there is one to show.
  final String? detail;

  /// The MoveAxis rate in degrees per second. For a rate the driver names
  /// without a speed ([index] set) only its sign reaches the mount.
  final double degPerSec;

  /// The speed as a multiple of sidereal, when known.
  final double? multiple;

  /// The driver's fixed rate ([MountMoveRate.index]) the move selects.
  final int? index;

  @override
  bool operator ==(Object other) =>
      other is MountJogRate &&
      other.key == key &&
      other.label == label &&
      other.detail == detail &&
      other.degPerSec == degPerSec &&
      other.multiple == multiple &&
      other.index == index;

  @override
  int get hashCode =>
      Object.hash(key, label, detail, degPerSec, multiple, index);

  @override
  String toString() => detail == null ? label : '$label · $detail';
}

/// The rates the Move rate dropdown offers, slowest first, and whether they
/// come from the driver ([reported] false: standard steps).
class MountJogRates {
  const MountJogRates(this.rates, {required this.reported});

  final List<MountJogRate> rates;
  final bool reported;
}

/// Decide the pad's behavior from the driver's advertised capabilities. Unknown
/// capabilities fail closed to [MountJogMode.unavailable].
MountJogMode mountJogModeFor(MountCapabilities? capabilities) {
  if (capabilities == null) return MountJogMode.unavailable;
  if (capabilities.canMoveAxis) return MountJogMode.slew;
  if (capabilities.canPulseGuide) return MountJogMode.pulse;
  return MountJogMode.unavailable;
}

/// The Move rate entries for the rates a mount reports.
///
/// - A fixed rate the driver names (an INDI slew-rate switch) is one entry
///   under its own name.
/// - A range of speeds (ASCOM `AxisRates`) offers the standard steps inside
///   it; a range no standard step falls in (a driver's fixed speed, reported
///   as Minimum == Maximum) offers its own speed. The fastest speed reported
///   is `Max`, and no entry is faster.
/// - Nothing reported falls back to [kMountJogFallbackMultiples].
MountJogRates mountJogRates(List<MountMoveRate> reported) {
  final named = <MountJogRate>[];
  final ranges = <({double min, double max})>[];
  for (final rate in reported) {
    final min = rate.minDegS;
    final max = rate.maxDegS;
    final index = rate.index;
    if (index != null) {
      final speed = max ?? min;
      named.add(
        MountJogRate(
          key: 'i$index',
          label: _driverLabel(rate.label, index),
          detail: speed == null ? null : _speedText(speed),
          degPerSec: speed ?? kSiderealDegPerSec,
          multiple: speed == null ? null : speed / kSiderealDegPerSec,
          index: index,
        ),
      );
    } else if (min != null &&
        max != null &&
        min.isFinite &&
        max.isFinite &&
        max > 0 &&
        min <= max) {
      ranges.add((min: min < 0 ? 0 : min, max: max));
    }
  }
  if (named.isNotEmpty) return MountJogRates(named, reported: true);
  if (ranges.isEmpty) {
    return MountJogRates([
      for (final multiple in kMountJogFallbackMultiples)
        _step(multiple * kSiderealDegPerSec),
    ], reported: false);
  }

  final fastest = ranges.map((r) => r.max).reduce((a, b) => a > b ? a : b);
  bool inside(double speed, ({double min, double max}) r) =>
      r.min <= speed && speed <= r.max;
  final speeds = <double>{
    for (final multiple in kMountJogRangeMultiples)
      if (ranges.any((r) => inside(multiple * kSiderealDegPerSec, r)))
        multiple * kSiderealDegPerSec,
    for (final r in ranges)
      if (!kMountJogRangeMultiples.any(
        (multiple) => inside(multiple * kSiderealDegPerSec, r),
      ))
        r.max,
  }.where((speed) => speed < fastest).toList()
    ..sort();
  final steps = <MountJogRate>[];
  for (final speed in speeds) {
    final step = _step(speed);
    if (steps.every((s) => s.key != step.key)) steps.add(step);
  }
  return MountJogRates([
    ...steps,
    MountJogRate(
      key: 'max',
      label: 'Max',
      detail: _speedText(fastest),
      degPerSec: fastest,
      multiple: fastest / kSiderealDegPerSec,
    ),
  ], reported: true);
}

MountJogRate _step(double degPerSec) {
  final multiple = degPerSec / kSiderealDegPerSec;
  return MountJogRate(
    key: 'x${_multipleText(multiple)}',
    label: '${_multipleText(multiple)}×',
    detail: _degText(degPerSec),
    degPerSec: degPerSec,
    multiple: multiple,
  );
}

/// `16× · 0.067°/s`.
String _speedText(double degPerSec) =>
    '${_multipleText(degPerSec / kSiderealDegPerSec)}× · ${_degText(degPerSec)}';

String _degText(double degPerSec) =>
    '${degPerSec.toStringAsFixed(degPerSec < 1 ? 3 : 2)}°/s';

String _multipleText(double multiple) {
  if (multiple >= 10) return multiple.round().toString();
  final rounded = (multiple * 10).round() / 10;
  return rounded == rounded.roundToDouble()
      ? rounded.toInt().toString()
      : rounded.toString();
}

/// The driver's name for a fixed rate: INDI's standard `SLEW_CENTERING` reads
/// as "Centering"; a driver that names none gets its position.
String _driverLabel(String? label, int index) {
  final text = label?.trim();
  if (text == null || text.isEmpty) return 'Rate ${index + 1}';
  final standard = RegExp(r'^SLEW_([A-Z]+)$').firstMatch(text);
  if (standard == null) return text;
  final word = standard[1]!.toLowerCase();
  return '${word[0].toUpperCase()}${word.substring(1)}';
}

/// The rate the pad starts on: a rate the driver names as centering, else
/// the fastest one up to a centering speed ([kMountJogDefaultMultiple]),
/// else the slowest. Never `Max` while there is another rate.
MountJogRate defaultMountJogRate(List<MountJogRate> rates) {
  final choices = [
    for (final rate in rates)
      if (rate.key != 'max') rate,
  ];
  if (choices.isEmpty) return rates.first;
  for (final rate in choices) {
    final label = rate.label.toLowerCase();
    if (label.startsWith('center') || label.startsWith('centre')) return rate;
  }
  MountJogRate? centering;
  for (final rate in choices) {
    final multiple = rate.multiple;
    if (multiple != null && multiple <= kMountJogDefaultMultiple * 1.25) {
      centering = rate;
    }
  }
  return centering ?? choices.first;
}

/// Map a compass direction and speed onto the MoveAxis pair.
///
/// axis 0 is the primary (RA / azimuth) axis and axis 1 the secondary (Dec /
/// altitude); a positive rate moves north or east and a negative one south or
/// west, matching `DeviceBackend.mountMoveAxis`.
({int axis, double rate}) mountJogAxis(String direction, double degPerSec) {
  final magnitude = degPerSec.abs();
  return switch (direction.toLowerCase()) {
    'east' => (axis: 0, rate: magnitude),
    'west' => (axis: 0, rate: -magnitude),
    'north' => (axis: 1, rate: magnitude),
    'south' => (axis: 1, rate: -magnitude),
    _ => throw ArgumentError.value(
        direction,
        'direction',
        'must be north, south, east or west',
      ),
  };
}

/// The guide pulse length the [MountJogMode.pulse] fallback sends:
/// [kMountJogPulseMs] inside the range the mount reports.
int mountJogPulseMs(MountCapabilities? capabilities) {
  var ms = kMountJogPulseMs;
  final min = capabilities?.minPulseGuideMs?.ceil();
  final max = capabilities?.maxPulseGuideMs?.floor();
  if (min != null && ms < min) ms = min;
  if (max != null && max > 0 && ms > max) ms = max;
  return ms;
}
