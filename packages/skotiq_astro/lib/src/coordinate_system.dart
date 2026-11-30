import 'dart:math' as math;

import 'astronomy/astronomy_calculations.dart';
import 'format/coordinate_format.dart';

/// Great-circle separation between two catalog positions.
///
/// The one place in the package that turns a pair of [CelestialCoordinate]s
/// into an angle. RA is in DEGREES here — a hand-rolled copy taking RA in
/// hours reads correctly and is wrong by 15x.
extension CelestialSeparation on CelestialCoordinate {
  /// Angular distance to [other], in degrees.
  double separationDegrees(CelestialCoordinate other) =>
      AstronomyCalculations.angularSeparation(
        ra1Deg: raDegrees,
        dec1Deg: dec,
        ra2Deg: other.raDegrees,
        dec2Deg: other.dec,
      );
}

/// The entry of [items] nearest on the sky to ([raDeg], [decDeg]), with its
/// great-circle separation in degrees.
///
/// [raDegOf] and [decDegOf] read an entry's position in degrees. Only entries
/// at most [maxSeparationDeg] away count; on an exact tie the earlier entry
/// wins. Null when no entry qualifies.
({T item, double separationDeg})? nearestOnSky<T>(
  Iterable<T> items, {
  required double raDeg,
  required double decDeg,
  required double Function(T item) raDegOf,
  required double Function(T item) decDegOf,
  double maxSeparationDeg = double.infinity,
}) {
  T? best;
  var bestSep = double.infinity;
  for (final item in items) {
    final sep = AstronomyCalculations.angularSeparation(
      ra1Deg: raDeg,
      dec1Deg: decDeg,
      ra2Deg: raDegOf(item),
      dec2Deg: decDegOf(item),
    );
    if (sep <= maxSeparationDeg && sep < bestSep) {
      bestSep = sep;
      best = item;
    }
  }
  if (best == null) return null;
  return (item: best, separationDeg: bestSep);
}

/// Celestial coordinate in RA/Dec (J2000)
class CelestialCoordinate {
  /// Right Ascension in hours (0-24)
  final double ra;

  /// Declination in degrees (-90 to +90)
  final double dec;

  const CelestialCoordinate({required this.ra, required this.dec});

  /// Build from a right ascension expressed in DEGREES (0-360).
  ///
  /// Use this wherever the source data is published in degrees so the unit is
  /// stated at the point of definition — [ra] itself is hours, and passing a
  /// degree value to the default constructor silently multiplies every derived
  /// position by 15.
  const CelestialCoordinate.fromDegrees({
    required double raDegrees,
    required double decDegrees,
  }) : ra = raDegrees / 15,
       dec = decDegrees;

  double get raDegrees => ra * 15;

  double get raRadians => raDegrees * math.pi / 180;

  double get decRadians => dec * math.pi / 180;

  @override
  String toString() =>
      'RA: ${CoordinateFormat.raReadout(ra)}, '
      'Dec: ${CoordinateFormat.decReadout(dec)}';
}
