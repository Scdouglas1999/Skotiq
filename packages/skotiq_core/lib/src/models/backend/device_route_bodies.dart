/// Bodies of the `DeviceApi` routes whose value types the bridge declares:
/// the host writes them with `toJson`, the network backend reads them with
/// the matching `fromJson` function.
library;

import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        CameraRecommendedSettings,
        MountSite,
        MountSiteCapabilities,
        MountTimeInfo;
import 'package:skotiq_remote_protocol/codec.dart';

/// `GET /api/mount/site-capabilities`.
extension MountSiteCapabilitiesBody on MountSiteCapabilities {
  Map<String, Object?> toJson() => {
    'canReadSite': canReadSite,
    'canWriteSite': canWriteSite,
    'canReadTime': canReadTime,
    'canWriteTime': canWriteTime,
  };
}

MountSiteCapabilities mountSiteCapabilitiesFromJson(Map<String, dynamic> json) {
  const row = 'mount site capabilities';
  return MountSiteCapabilities(
    canReadSite: requiredBool(json, 'canReadSite', row),
    canWriteSite: requiredBool(json, 'canWriteSite', row),
    canReadTime: requiredBool(json, 'canReadTime', row),
    canWriteTime: requiredBool(json, 'canWriteTime', row),
  );
}

/// `GET /api/mount/site`. Longitude is east-positive.
extension MountSiteBody on MountSite {
  Map<String, Object?> toJson() => {
    'latitudeDeg': latitudeDeg,
    'longitudeDeg': longitudeDeg,
    'elevationM': elevationM,
  };
}

MountSite mountSiteFromJson(Map<String, dynamic> json) {
  const row = 'mount site';
  return MountSite(
    latitudeDeg: requiredDouble(json, 'latitudeDeg', row),
    longitudeDeg: requiredDouble(json, 'longitudeDeg', row),
    elevationM: optionalDouble(json, 'elevationM', row),
  );
}

/// `GET /api/mount/time`.
extension MountTimeInfoBody on MountTimeInfo {
  Map<String, Object?> toJson() => {
    'utcUnixSeconds': utcUnixSeconds,
    'utcOffsetHours': utcOffsetHours,
  };
}

MountTimeInfo mountTimeInfoFromJson(Map<String, dynamic> json) {
  const row = 'mount time';
  return MountTimeInfo(
    utcUnixSeconds: requiredInt(json, 'utcUnixSeconds', row, min: -1 << 62),
    utcOffsetHours: requiredDouble(json, 'utcOffsetHours', row),
  );
}

/// The native gains and offset are `i32`.
const _i32Min = -0x80000000;

/// `GET /api/camera/recommended-settings`. A value the vendor SDK does not
/// report is null, never a default.
extension CameraRecommendedSettingsBody on CameraRecommendedSettings {
  Map<String, Object?> toJson() => {
    'unityGain': unityGain,
    'hcgGain': hcgGain,
    'defaultOffset': defaultOffset,
    'recommendedCoolingSetpointC': recommendedCoolingSetpointC,
    'notes': notes,
  };
}

CameraRecommendedSettings cameraRecommendedSettingsFromJson(
  Map<String, dynamic> json,
) {
  const row = 'camera recommended settings';
  return CameraRecommendedSettings(
    unityGain: optionalInt(json, 'unityGain', row, min: _i32Min),
    hcgGain: optionalInt(json, 'hcgGain', row, min: _i32Min),
    defaultOffset: optionalInt(json, 'defaultOffset', row, min: _i32Min),
    recommendedCoolingSetpointC: optionalDouble(
      json,
      'recommendedCoolingSetpointC',
      row,
    ),
    notes: requiredString(json, 'notes', row, allowEmpty: true),
  );
}
