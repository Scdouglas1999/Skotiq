/// Device capability models: what each device can do, and the state its
/// driver reported with it. The models are generated from the FRB types
/// (`device_capabilities.g.dart`); this library holds what is written by hand.
library;

import 'dart:math' as math;

import '../imaging/gain_kind.dart';

part 'device_capabilities.g.dart';

enum TrackingRate { sidereal, lunar, solar, king, custom }

/// The cooler setpoint range [caps] reports, or null when it reports none or
/// one with its ends the wrong way round.
({double min, double max})? coolerSetpointRange(CameraCapabilities? caps) {
  final min = caps?.coolerMinTempC;
  final max = caps?.coolerMaxTempC;
  if (min == null || max == null || !min.isFinite || !max.isFinite) {
    return null;
  }
  if (min >= max) return null;
  return (min: min, max: max);
}

/// The absolute angles a rotator takes: the range [caps] reports, or a full
/// 0..360 turn when the driver reports none or one with its ends the wrong
/// way round.
({double min, double max}) rotatorAngleRange(RotatorCapabilities? caps) {
  final min = caps?.minAngleDeg;
  final max = caps?.maxAngleDeg;
  if (min == null ||
      max == null ||
      !min.isFinite ||
      !max.isFinite ||
      min >= max) {
    return (min: 0.0, max: 360.0);
  }
  return (min: min, max: max);
}

mixin _CameraSensitivity {
  List<int> get isoSpeeds;
  int? get gainMin;
  int? get gainMax;
  bool get canSetGain;
  bool get canSetOffset;

  /// What the camera's exposure-sensitivity control takes.
  ExposureSensitivity get sensitivity => isoSpeeds.isNotEmpty
      ? IsoSensitivity(isoSpeeds)
      : GainSensitivity(
          min: gainMin,
          max: gainMax,
          hasGain: canSetGain,
          hasOffset: canSetOffset,
        );
}

/// What a camera's exposure-sensitivity control takes: a gain number
/// (astronomy cameras) or one of the ISO speeds a DSLR or mirrorless body
/// offers. The stored value is the same number either way (`GAIN` is the ISO
/// speed for DSLR frames); this decides the word, the control and the text.
sealed class ExposureSensitivity {
  const ExposureSensitivity();

  /// The sensitivity of a camera whose capabilities are [caps]; a camera not
  /// yet known reads as gain.
  static ExposureSensitivity of(CameraCapabilities? caps) =>
      caps?.sensitivity ?? const GainSensitivity();

  /// The field label: "Gain" or "ISO".
  String get label;

  /// [value] in a sentence: "gain 100" or "ISO 800".
  String describe(int value);

  /// [value] as a compact token, as in "g100 o50" or "ISO 800".
  String abbreviate(int value);

  /// Whether the camera has a gain (or ISO) control. Some CCDs (FLI, Atik)
  /// have none.
  bool get hasGain;

  /// Whether the camera also has an offset control. DSLR and mirrorless
  /// bodies have none.
  bool get hasOffset;

  /// The gain and offset an exposure command to this camera sets: null for a
  /// control the camera does not have.
  ({int? gain, int? offset}) commanded({
    required int gain,
    required int offset,
  }) => (gain: hasGain ? gain : null, offset: hasOffset ? offset : null);

  /// The value the camera takes for [requested].
  int accept(int requested);

  /// The lowest and highest value the camera reports it takes; null when it
  /// reports none.
  int? get lowest;
  int? get highest;

  /// What a frame from this camera records its gain as.
  GainKind get gainKind;
}

class GainSensitivity extends ExposureSensitivity {
  /// A camera not yet known has both controls until it says otherwise.
  const GainSensitivity({
    this.min,
    this.max,
    this.hasGain = true,
    this.hasOffset = true,
  });

  final int? min;
  final int? max;

  @override
  final bool hasGain;

  @override
  final bool hasOffset;

  @override
  String get label => 'Gain';

  @override
  String describe(int value) => 'gain $value';

  @override
  String abbreviate(int value) => 'g$value';

  @override
  GainKind get gainKind => GainKind.gain;

  @override
  int? get lowest => min;

  @override
  int? get highest => max;

  @override
  int accept(int requested) {
    var value = requested;
    if (min != null && value < min!) value = min!;
    if (max != null && value > max!) value = max!;
    return value;
  }

  @override
  bool operator ==(Object other) =>
      other is GainSensitivity &&
      other.min == min &&
      other.max == max &&
      other.hasGain == hasGain &&
      other.hasOffset == hasOffset;

  @override
  int get hashCode => Object.hash(min, max, hasGain, hasOffset);
}

class IsoSensitivity extends ExposureSensitivity {
  IsoSensitivity(List<int> speeds) : speeds = List.unmodifiable(speeds);

  /// Lowest first.
  final List<int> speeds;

  @override
  String get label => 'ISO';

  @override
  String describe(int value) => 'ISO $value';

  @override
  String abbreviate(int value) => 'ISO $value';

  @override
  bool get hasGain => true;

  @override
  bool get hasOffset => false;

  @override
  GainKind get gainKind => GainKind.iso;

  @override
  int? get lowest => speeds.firstOrNull;

  @override
  int? get highest => speeds.lastOrNull;

  /// The offered speed nearest to [requested] by ratio, the way the camera
  /// drivers choose; a tie goes to the lower speed.
  @override
  int accept(int requested) {
    final wanted = math.log(math.max(requested, 1));
    var best = speeds.first;
    for (final speed in speeds) {
      if ((math.log(speed) - wanted).abs() < (math.log(best) - wanted).abs()) {
        best = speed;
      }
    }
    return best;
  }

  @override
  bool operator ==(Object other) =>
      other is IsoSensitivity && _sameList(other.speeds, speeds);

  @override
  int get hashCode => Object.hashAll(speeds);
}

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One rate a mount reports for moving an axis by hand: a range of speeds
/// (an ASCOM `AxisRates` entry) or one fixed speed the driver names (an INDI
/// slew-rate switch). A speed the driver does not state is null.
class MountMoveRate {
  const MountMoveRate({this.label, this.minDegS, this.maxDegS, this.index});

  /// The driver's own name for the rate.
  final String? label;

  /// Degrees per second.
  final double? minDegS;

  /// Degrees per second.
  final double? maxDegS;

  /// The position of a fixed rate in the driver's list; a move at this rate
  /// names it.
  final int? index;

  factory MountMoveRate.fromJson(Map<String, dynamic> json) => MountMoveRate(
    label: json['label'] as String?,
    minDegS: (json['minDegS'] as num?)?.toDouble(),
    maxDegS: (json['maxDegS'] as num?)?.toDouble(),
    index: json['index'] as int?,
  );

  Map<String, dynamic> toJson() => {
    'label': label,
    'minDegS': minDegS,
    'maxDegS': maxDegS,
    'index': index,
  };

  @override
  bool operator ==(Object other) =>
      other is MountMoveRate &&
      other.label == label &&
      other.minDegS == minDegS &&
      other.maxDegS == maxDegS &&
      other.index == index;

  @override
  int get hashCode => Object.hash(label, minDegS, maxDegS, index);

  @override
  String toString() =>
      'MountMoveRate(label: $label, minDegS: $minDegS, maxDegS: $maxDegS, '
      'index: $index)';
}

List<MountMoveRate> _parseMoveRates(dynamic list) => [
  if (list is List)
    for (final rate in list)
      MountMoveRate.fromJson((rate as Map).cast<String, dynamic>()),
];

List<TrackingRate> _parseTrackingRates(dynamic list) {
  if (list == null) return [];
  return (list as List)
      .map((e) => _parseTrackingRate(e) ?? TrackingRate.sidereal)
      .toList();
}

TrackingRate? _parseTrackingRate(dynamic value) {
  if (value == null) return null;
  final str = value.toString().toLowerCase();
  return switch (str) {
    'sidereal' => TrackingRate.sidereal,
    'lunar' => TrackingRate.lunar,
    'solar' => TrackingRate.solar,
    'king' => TrackingRate.king,
    'custom' => TrackingRate.custom,
    _ => null,
  };
}
