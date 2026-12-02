/// Plain request bodies of the DepthLock routes (`DepthLockApi`). Bodies that
/// carry a goal definition, a reference or a measurement are those core
/// models' own JSON.
library;

import 'request_body.dart';

/// `POST /api/depthlock/goals/{goalId}/preferences`. [expectedRevision] is
/// the goal revision the change was made against.
class DepthLockPreferencesRequest {
  const DepthLockPreferencesRequest({
    required this.expectedRevision,
    required this.enabled,
    required this.automaticCompletion,
  });

  final int expectedRevision;
  final bool enabled;
  final bool automaticCompletion;

  Map<String, Object?> toJson() => {
    'expectedRevision': expectedRevision,
    'enabled': enabled,
    'automaticCompletion': automaticCompletion,
  };

  factory DepthLockPreferencesRequest.fromBody(RequestBody body) =>
      DepthLockPreferencesRequest(
        expectedRevision: body.requireInt('expectedRevision', min: 0),
        enabled: body.requireBool('enabled'),
        automaticCompletion: body.requireBool('automaticCompletion'),
      );
}

/// A file on the host: the frame a goal ingests, or the reference to
/// inspect.
class DepthLockPathRequest {
  const DepthLockPathRequest({required this.path});

  final String path;

  Map<String, Object?> toJson() => {'path': path};

  factory DepthLockPathRequest.fromBody(RequestBody body) =>
      DepthLockPathRequest(path: body.requireString('path', maxLength: 4096));
}

/// `POST /api/depthlock/measurement/suggest-floor`. A null
/// [pixelScaleArcsec] is left out, and the host reads it from the reference's
/// header.
class DepthLockFloorRequest {
  const DepthLockFloorRequest({
    required this.referencePath,
    required this.darkPath,
    required this.flatPath,
    required this.scaleArcsec,
    this.pixelScaleArcsec,
  });

  final String referencePath;
  final String darkPath;
  final String flatPath;
  final double scaleArcsec;
  final double? pixelScaleArcsec;

  Map<String, Object?> toJson() => {
    'referencePath': referencePath,
    'darkPath': darkPath,
    'flatPath': flatPath,
    'scaleArcsec': scaleArcsec,
    'pixelScaleArcsec': ?pixelScaleArcsec,
  };

  factory DepthLockFloorRequest.fromBody(RequestBody body) =>
      DepthLockFloorRequest(
        referencePath: body.requireString('referencePath', maxLength: 4096),
        darkPath: body.requireString('darkPath', maxLength: 4096),
        flatPath: body.requireString('flatPath', maxLength: 4096),
        scaleArcsec: body.requireDouble('scaleArcsec', min: 0),
        pixelScaleArcsec: body.optionalDouble('pixelScaleArcsec', min: 0),
      );
}
