/// Plain request bodies of the co-imaging routes.
library;

import 'request_body.dart';

/// `CoImagingApi.createSession`: a co-imaging session on [targetName] (radius
/// 1.5 degrees when absent).
class CoImagingSessionCreateRequest {
  const CoImagingSessionCreateRequest({
    required this.targetName,
    required this.raDeg,
    required this.decDeg,
    this.radiusDeg = 1.5,
    this.rigId,
  });

  final String targetName;
  final double raDeg;
  final double decDeg;
  final double radiusDeg;
  final String? rigId;

  Map<String, Object?> toJson() => {
    'targetName': targetName,
    'raDeg': raDeg,
    'decDeg': decDeg,
    'radiusDeg': radiusDeg,
    'rigId': ?rigId,
  };

  factory CoImagingSessionCreateRequest.fromBody(RequestBody body) =>
      CoImagingSessionCreateRequest(
        targetName: body.requireString('targetName'),
        raDeg: body.requireDouble('raDeg'),
        decDeg: body.requireDouble('decDeg'),
        radiusDeg: body.optionalDouble('radiusDeg') ?? 1.5,
        rigId: body.optionalString('rigId'),
      );
}

/// `CoImagingApi.autoBaton`: the baton hand-off plan for a site at
/// [latitudeDeg], [longitudeDeg].
class AutoBatonRequest {
  const AutoBatonRequest({
    required this.latitudeDeg,
    required this.longitudeDeg,
    this.altitudeFloorDeg,
  });

  final double latitudeDeg;
  final double longitudeDeg;
  final double? altitudeFloorDeg;

  Map<String, Object?> toJson() => {
    'latitudeDeg': latitudeDeg,
    'longitudeDeg': longitudeDeg,
    'altitudeFloorDeg': ?altitudeFloorDeg,
  };

  factory AutoBatonRequest.fromBody(RequestBody body) => AutoBatonRequest(
    latitudeDeg: body.requireDouble('latitudeDeg'),
    longitudeDeg: body.requireDouble('longitudeDeg'),
    altitudeFloorDeg: body.optionalDouble('altitudeFloorDeg'),
  );
}
