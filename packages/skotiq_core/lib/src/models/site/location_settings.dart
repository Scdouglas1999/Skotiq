import 'package:skotiq_remote_protocol/codec.dart';

/// Location settings for observer position
class LocationSettings {
  final double latitude;
  final double longitude;
  final double elevation;

  const LocationSettings({
    this.latitude = 0.0,
    this.longitude = 0.0,
    this.elevation = 0.0,
  });

  LocationSettings copyWith({
    double? latitude,
    double? longitude,
    double? elevation,
  }) {
    return LocationSettings(
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      elevation: elevation ?? this.elevation,
    );
  }

  /// The body of `GET /api/location`: where the host is by its internet
  /// address.
  Map<String, Object?> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
    'elevation': elevation,
  };

  factory LocationSettings.fromJson(Map<String, dynamic> json) {
    const row = 'internet location';
    return LocationSettings(
      latitude: requiredDouble(json, 'latitude', row),
      longitude: requiredDouble(json, 'longitude', row),
      elevation: requiredDouble(json, 'elevation', row),
    );
  }
}
