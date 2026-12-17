import 'dart:math' as math;

/// Great-circle distance between two sites, in kilometers.
double siteDistanceKm(
  double latitude1,
  double longitude1,
  double latitude2,
  double longitude2,
) {
  const earthRadiusKm = 6371.0;
  double rad(double degrees) => degrees * math.pi / 180;
  final dLat = rad(latitude2 - latitude1);
  final dLon = rad(longitude2 - longitude1);
  final a =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(latitude1)) *
          math.cos(rad(latitude2)) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * earthRadiusKm * math.asin(math.min(1, math.sqrt(a)));
}

/// Where a location reported for the rig came from.
enum NewSiteSource {
  /// The mount's own site setting.
  mount('the mount'),

  /// A site entered or detected on this computer (typed, picked on the map,
  /// or found by Detect location).
  thisComputer('this computer');

  const NewSiteSource(this.label);
  final String label;
}

/// A location for the rig far enough from the stored site to ask whether
/// this is a new site.
class NewSiteCandidate {
  const NewSiteCandidate({
    required this.latitude,
    required this.longitude,
    required this.source,
    required this.distanceKm,
    required this.storedIsCandidate,
    this.elevation,
  });

  final double latitude;
  final double longitude;
  final double? elevation;
  final NewSiteSource source;

  /// How far it is from the site stored before it.
  final double distanceKm;

  /// The stored site already is this location (it was entered or detected
  /// here), so updating it is not one of the offers.
  final bool storedIsCandidate;

  /// The key the question is asked once for: the place, to about 1 km.
  String get key =>
      '${latitude.toStringAsFixed(2)},${longitude.toStringAsFixed(2)}';
}

/// What the operator chose to do about a new site.
class NewSiteChoices {
  const NewSiteChoices({
    this.updateSite = false,
    this.reviewHorizon = false,
    this.changeOutputFolder = false,
    this.markAlignmentStale = false,
  });

  final bool updateSite;
  final bool reviewHorizon;
  final bool changeOutputFolder;

  /// Polar alignment and guide calibration were done somewhere else.
  final bool markAlignmentStale;
}

/// The candidate to ask about, or null: off when [promptKm] is 0, never for
/// an unset stored site, never twice for the same place ([askedKeys]).
NewSiteCandidate? newSiteCandidate({
  required double promptKm,
  required double? storedLatitude,
  required double? storedLongitude,
  required double latitude,
  required double longitude,
  required NewSiteSource source,
  required Set<String> askedKeys,
  bool storedIsCandidate = false,
  double? elevation,
}) {
  if (!(promptKm > 0) || storedLatitude == null || storedLongitude == null) {
    return null;
  }
  if (storedLatitude == 0 && storedLongitude == 0) return null;
  final distance = siteDistanceKm(
    storedLatitude,
    storedLongitude,
    latitude,
    longitude,
  );
  if (distance <= promptKm) return null;
  final candidate = NewSiteCandidate(
    latitude: latitude,
    longitude: longitude,
    elevation: elevation,
    source: source,
    distanceKm: distance,
    storedIsCandidate: storedIsCandidate,
  );
  return askedKeys.contains(candidate.key) ? null : candidate;
}
