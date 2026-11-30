/// Device status models: what a connected device reports now. The models
/// are generated from the FRB types (`device_status.g.dart`); this library
/// holds what is written by hand.
library;

import 'device_capabilities.dart' show TrackingRate;
import 'device_types.dart' show CameraState, PierSide;

part 'device_status.g.dart';

mixin _CurrentFilterName {
  int get position;
  List<String> get filterNames;

  String? get currentFilterName {
    if (position < 0 || position >= filterNames.length) return null;
    return filterNames[position];
  }
}

CameraState _parseCameraState(dynamic value) {
  if (value == null) return CameraState.idle;
  if (value is CameraState) return value;
  final str = value.toString().toLowerCase();
  return CameraState.values.firstWhere(
    (e) => e.name.toLowerCase() == str,
    orElse: () => CameraState.idle,
  );
}

PierSide _parsePierSide(dynamic value) {
  if (value == null) return PierSide.unknown;
  if (value is PierSide) return value;
  final str = value.toString().toLowerCase();
  return PierSide.values.firstWhere(
    (e) => e.name.toLowerCase() == str,
    orElse: () => PierSide.unknown,
  );
}

TrackingRate? _parseTrackingRate(dynamic value) {
  if (value == null) return null;
  if (value is TrackingRate) return value;
  final str = value.toString().toLowerCase();
  for (final rate in TrackingRate.values) {
    if (rate.name.toLowerCase() == str) return rate;
  }
  return null;
}

/// A capture a camera is keeping because its download failed. It never
/// stops an exposure; it is read off the camera when the user asks.
class RetainedCapture {
  const RetainedCapture({
    required this.deviceId,
    required this.cameraName,
    required this.location,
    required this.inCameraMemory,
    required this.reason,
    required this.retainedAt,
  });

  final String deviceId;
  final String cameraName;

  /// Where the file is on the camera.
  final String location;

  /// In the camera's memory rather than on its card: gone when the camera
  /// is switched off, and a later exposure can take its place.
  final bool inCameraMemory;

  /// Why the capture did not become a frame.
  final String reason;
  final DateTime retainedAt;

  /// Reads what [toJson] writes; every field is required, so a capture the
  /// host described in part is refused instead of listed with blanks.
  factory RetainedCapture.fromJson(Map<String, dynamic> json) =>
      RetainedCapture(
        deviceId: json['deviceId'] as String,
        cameraName: json['cameraName'] as String,
        location: json['location'] as String,
        inCameraMemory: json['inCameraMemory'] as bool,
        reason: json['reason'] as String,
        retainedAt: DateTime.fromMillisecondsSinceEpoch(
          (json['retainedAtMs'] as num).toInt(),
          isUtc: true,
        ),
      );

  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'cameraName': cameraName,
    'location': location,
    'inCameraMemory': inCameraMemory,
    'reason': reason,
    'retainedAtMs': retainedAt.millisecondsSinceEpoch,
  };
}
