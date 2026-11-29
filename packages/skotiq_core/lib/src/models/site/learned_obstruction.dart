import 'package:skotiq_remote_protocol/codec.dart';
import 'dart:convert';
import 'dart:math' as math;

/// A learned point blocks the sky within this many degrees of azimuth on
/// either side of it.
const double learnedObstructionHalfWidthDeg = 6;

/// A learned point blocks the sky up to this many degrees above it.
const double learnedObstructionMarginDeg = 1;

/// A point belongs to a site when its latitude and longitude are each within
/// this many degrees of the site's.
const double learnedObstructionSiteToleranceDeg = 0.05;

/// What a run does once the frame watch confirms an obstruction. The
/// confirmation is a guess from star counts and one probe frame, so the
/// default only tells the operator.
enum ObstructionAction {
  /// Tell the operator and keep imaging the target.
  notify('notify'),

  /// Skip to the next target that is up and clear; end the night when none
  /// is.
  moveOn('move_on');

  const ObstructionAction(this.wire);

  /// The value the native frame watch reads.
  final String wire;
}

/// One obstruction the run met: where on the sky it began, at which site,
/// when, and on which target.
class LearnedObstructionPoint {
  const LearnedObstructionPoint({
    required this.azimuthDeg,
    required this.altitudeDeg,
    required this.recordedAt,
    this.latitude,
    this.longitude,
    this.targetName,
  });

  final double azimuthDeg;
  final double altitudeDeg;
  final double? latitude;
  final double? longitude;
  final DateTime recordedAt;
  final String? targetName;

  /// Whether the point was recorded at the site at [latitude], [longitude].
  /// A point recorded with no site belongs to none.
  bool belongsToSite(double latitude, double longitude) {
    final lat = this.latitude;
    final lon = this.longitude;
    if (lat == null || lon == null) return false;
    var dLon = (lon - longitude).abs() % 360;
    if (dLon > 180) dLon = 360 - dLon;
    return (lat - latitude).abs() <= learnedObstructionSiteToleranceDeg &&
        dLon <= learnedObstructionSiteToleranceDeg;
  }

  /// Whether this point's azimuth band covers [azimuthDeg].
  bool covers(double azimuthDeg) =>
      azimuthDistanceDeg(this.azimuthDeg, azimuthDeg) <=
      learnedObstructionHalfWidthDeg;

  /// The highest blocked altitude.
  double get blockedUpToDeg => altitudeDeg + learnedObstructionMarginDeg;

  Map<String, Object?> toJson() => {
    'az': azimuthDeg,
    'alt': altitudeDeg,
    'lat': latitude,
    'lon': longitude,
    'at': recordedAt.toUtc().toIso8601String(),
    'target': targetName,
  };

  static LearnedObstructionPoint? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final az = raw['az'];
    final alt = raw['alt'];
    if (az is! num || alt is! num) return null;
    final lat = raw['lat'];
    final lon = raw['lon'];
    final at = raw['at'];
    final target = raw['target'];
    return LearnedObstructionPoint(
      azimuthDeg: _wrap360(az.toDouble()),
      altitudeDeg: alt.toDouble(),
      latitude: lat is num ? lat.toDouble() : null,
      longitude: lon is num ? lon.toDouble() : null,
      recordedAt:
          (at is String
              ? tryParseInstant(at, offsetless: Offsetless.local)
              : null) ??
          DateTime(0),
      targetName: target is String && target.isNotEmpty ? target : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LearnedObstructionPoint &&
      other.azimuthDeg == azimuthDeg &&
      other.altitudeDeg == altitudeDeg &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.recordedAt == recordedAt &&
      other.targetName == targetName;

  @override
  int get hashCode => Object.hash(
    azimuthDeg,
    altitudeDeg,
    latitude,
    longitude,
    recordedAt,
    targetName,
  );
}

/// Smallest angle between two azimuths, 0 to 180 degrees.
double azimuthDistanceDeg(double a, double b) {
  final d = (_wrap360(a) - _wrap360(b)).abs();
  return d > 180 ? 360 - d : d;
}

double _wrap360(double az) {
  final v = az % 360.0;
  return v < 0 ? v + 360.0 : v;
}

/// The altitude the learned [points] block at [azimuthDeg], or null when none
/// covers it.
double? learnedObstructionAltitudeAt(
  Iterable<LearnedObstructionPoint> points,
  double azimuthDeg,
) {
  double? blocked;
  for (final p in points) {
    if (!p.covers(azimuthDeg)) continue;
    blocked = blocked == null
        ? p.blockedUpToDeg
        : math.max(blocked, p.blockedUpToDeg);
  }
  return blocked;
}

List<LearnedObstructionPoint> decodeLearnedObstructionPoints(String? json) {
  if (json == null || json.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(json);
    if (decoded is! List) return const [];
    return List.unmodifiable(
      decoded
          .map(LearnedObstructionPoint.fromJson)
          .whereType<LearnedObstructionPoint>(),
    );
  } on FormatException {
    return const [];
  }
}

String encodeLearnedObstructionPoints(List<LearnedObstructionPoint> points) =>
    jsonEncode(points.map((p) => p.toJson()).toList());
