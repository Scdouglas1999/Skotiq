import 'dart:math' as math;

import '../site_change/new_site.dart' show siteDistanceKm;

/// A PHD2 calibration Skotiq saw complete, and the setup it was done on.
/// PHD2 does not say when a calibration was made or at what scale, so this
/// record is the only source of its age.
class GuideCalibrationRecord {
  const GuideCalibrationRecord({
    required this.at,
    this.raRate,
    this.decRate,
    this.rotationAngle,
    this.pixelScale,
    this.guideCamera,
    this.latitude,
    this.longitude,
  });

  factory GuideCalibrationRecord.fromJson(Map<String, dynamic> json) =>
      GuideCalibrationRecord(
        at: DateTime.parse(json['at'] as String),
        raRate: (json['raRate'] as num?)?.toDouble(),
        decRate: (json['decRate'] as num?)?.toDouble(),
        rotationAngle: (json['rotationAngle'] as num?)?.toDouble(),
        pixelScale: (json['pixelScale'] as num?)?.toDouble(),
        guideCamera: json['guideCamera'] as String?,
        latitude: (json['latitude'] as num?)?.toDouble(),
        longitude: (json['longitude'] as num?)?.toDouble(),
      );

  final DateTime at;

  /// PHD2's calibration rates, which tell this calibration from a later one.
  final double? raRate;
  final double? decRate;

  /// PHD2's RA axis angle, in degrees.
  final double? rotationAngle;

  /// Arcseconds per guide-camera pixel at the time.
  final double? pixelScale;
  final String? guideCamera;
  final double? latitude;
  final double? longitude;

  Map<String, dynamic> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'raRate': raRate,
    'decRate': decRate,
    'rotationAngle': rotationAngle,
    'pixelScale': pixelScale,
    'guideCamera': guideCamera,
    'latitude': latitude,
    'longitude': longitude,
  };
}

/// How the guider's current calibration stands against what Skotiq recorded.
class GuideCalibrationStanding {
  const GuideCalibrationStanding({
    required this.recorded,
    this.age,
    this.differences = const [],
  });

  /// Whether the calibration PHD2 holds is the one Skotiq saw complete.
  /// False for one made in PHD2 alone, or restored from a PHD2 profile.
  final bool recorded;

  /// Since it was made; null when it was not [recorded].
  final Duration? age;

  /// What changed since it was made: "the guide camera", "the guide pixel
  /// scale (1.41″ then, 2.10″ now)", "the site (85 km away)", "the site was
  /// marked as new". Empty when nothing did or it was not [recorded].
  final List<String> differences;

  Map<String, dynamic> toJson() => {
    'recorded': recorded,
    'ageSeconds': age?.inSeconds,
    'differences': differences,
  };
}

/// Rates within this fraction, and angles within [_sameAngle] degrees, are
/// the same calibration. A new calibration of the same setup differs by
/// more than either.
const _sameRate = 0.005;
const _sameAngle = 0.5;

/// Pixel scales further apart than this fraction are a different setup.
const _sameScale = 0.05;

/// Sites further apart than this are a different site for a calibration.
const calibrationSiteKm = 5.0;

bool _close(double? a, double? b, double fraction) {
  if (a == null || b == null || a == 0) return a == b;
  return ((a - b) / a).abs() <= fraction;
}

bool _sameAngleOf(double? a, double? b) {
  if (a == null || b == null) return a == b;
  final apart = ((a - b) % 360).abs();
  return math.min(apart, 360 - apart) <= _sameAngle;
}

/// Compares the calibration PHD2 holds ([raRate], [decRate]) with [record]
/// and the setup now. Null when PHD2 holds none.
GuideCalibrationStanding? guideCalibrationStanding({
  required bool calibrated,
  required double? raRate,
  required double? decRate,
  required GuideCalibrationRecord? record,
  required DateTime now,
  double? rotationAngle,
  double? pixelScale,
  String? guideCamera,
  double? latitude,
  double? longitude,
  DateTime? siteMarkedNewAt,
}) {
  if (!calibrated) return null;
  final same =
      record != null &&
      _close(record.raRate, raRate, _sameRate) &&
      _close(record.decRate, decRate, _sameRate) &&
      _sameAngleOf(record.rotationAngle, rotationAngle);
  if (!same) return const GuideCalibrationStanding(recorded: false);
  final differences = <String>[];
  final camera = guideCamera?.trim();
  final thenCamera = record.guideCamera?.trim();
  if (camera != null &&
      camera.isNotEmpty &&
      thenCamera != null &&
      thenCamera.isNotEmpty &&
      camera != thenCamera) {
    differences.add('the guide camera ($thenCamera then, $camera now)');
  }
  final thenScale = record.pixelScale;
  if (pixelScale != null &&
      thenScale != null &&
      !_close(thenScale, pixelScale, _sameScale)) {
    differences.add(
      'the guide pixel scale (${thenScale.toStringAsFixed(2)}″ then, '
      '${pixelScale.toStringAsFixed(2)}″ now)',
    );
  }
  final thenLat = record.latitude;
  final thenLon = record.longitude;
  if (latitude != null &&
      longitude != null &&
      thenLat != null &&
      thenLon != null) {
    final km = siteDistanceKm(thenLat, thenLon, latitude, longitude);
    if (km > calibrationSiteKm) {
      differences.add('the site (${km.round()} km away)');
    }
  }
  if (siteMarkedNewAt != null && siteMarkedNewAt.isAfter(record.at)) {
    differences.add('the site was marked as new');
  }
  return GuideCalibrationStanding(
    recorded: true,
    age: now.difference(record.at),
    differences: differences,
  );
}
