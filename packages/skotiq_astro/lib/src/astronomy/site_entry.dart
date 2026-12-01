import 'site_angle.dart';

/// The observing site as an operator typed it: latitude, longitude and
/// elevation text, and what that text amounts to.
///
/// Latitude and longitude take decimal degrees or degrees, minutes, seconds
/// ([parseSiteLatitude], [parseSiteLongitude]); elevation is meters. A blank
/// field is not an error. A site needs both coordinates, or neither.
class SiteEntry {
  const SiteEntry({
    this.latitude = '',
    this.longitude = '',
    this.elevation = '',
  });

  static const double minElevationM = -500;
  static const double maxElevationM = 10000;

  final String latitude;
  final String longitude;
  final String elevation;

  String get _lat => latitude.trim();
  String get _lon => longitude.trim();
  String get _elev => elevation.trim();

  String? get latitudeError {
    if (_lat.isEmpty || parseSiteLatitude(_lat) != null) return null;
    return 'Latitude must be between -90 and 90: decimal degrees (40.71) or '
        'degrees, minutes, seconds (40 42 36 N).';
  }

  String? get longitudeError {
    if (_lon.isEmpty || parseSiteLongitude(_lon) != null) return null;
    return 'Longitude must be between -180 and 180: decimal degrees (-74.01) '
        'or degrees, minutes, seconds (74 0 36 W).';
  }

  String? get elevationError {
    if (_elev.isEmpty || parseSiteElevation(_elev) != null) return null;
    return 'Elevation must be between -500 and 10000 m.';
  }

  /// Why this entry cannot stand as the site, or null when it can (a usable
  /// pair, or no site at all).
  String? get blockingReason =>
      latitudeError ??
      longitudeError ??
      elevationError ??
      (_lat.isEmpty != _lon.isEmpty
          ? 'Enter both latitude and longitude, or clear both to skip this '
                'step.'
          : null);

  /// Both coordinates are present and readable.
  bool get hasSite =>
      _lat.isNotEmpty &&
      _lon.isNotEmpty &&
      latitudeError == null &&
      longitudeError == null;

  /// Both coordinates are blank: no site.
  bool get isCleared => _lat.isEmpty && _lon.isEmpty;

  /// The site this entry stands for, or null unless [hasSite] and the
  /// elevation reads. A blank elevation is 0 m, the app's "not set" elevation.
  ({double latitude, double longitude, double elevation})? get site {
    if (!hasSite || elevationError != null) return null;
    return (
      latitude: parseSiteLatitude(_lat)!,
      longitude: parseSiteLongitude(_lon)!,
      elevation: _elev.isEmpty ? 0.0 : parseSiteElevation(_elev)!,
    );
  }

  SiteEntry copyWith({
    String? latitude,
    String? longitude,
    String? elevation,
  }) => SiteEntry(
    latitude: latitude ?? this.latitude,
    longitude: longitude ?? this.longitude,
    elevation: elevation ?? this.elevation,
  );

  @override
  bool operator ==(Object other) =>
      other is SiteEntry &&
      other.latitude == latitude &&
      other.longitude == longitude &&
      other.elevation == elevation;

  @override
  int get hashCode => Object.hash(latitude, longitude, elevation);
}

/// A site elevation in meters, or null when it is not a number in
/// [SiteEntry.minElevationM]..[SiteEntry.maxElevationM].
double? parseSiteElevation(String input) {
  final value = double.tryParse(input.trim());
  if (value == null ||
      value < SiteEntry.minElevationM ||
      value > SiteEntry.maxElevationM) {
    return null;
  }
  return value;
}

/// A coordinate as the site fields show it: no trailing ".0" on a whole
/// degree.
String siteFieldText(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value.toString();
}
