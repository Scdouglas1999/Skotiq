/// Request bodies of the device command routes (`DeviceApi`, `DomeApi`) and
/// the plain answers a client reads from them. Every command names the
/// device it drives by [DeviceCommand.deviceId]. The host reads the bodies
/// with its own request validation (a 400 per field); clients encode them
/// here.
library;

import 'dart:convert';

import '../wire/json_fields.dart';
import 'request_body.dart';

/// A command whose body is only the device it drives: park, unpark, abort,
/// halt, set-park, find-home, the dome shutter and the mount guard's
/// acknowledge and confirm-home.
class DeviceCommand {
  const DeviceCommand(this.deviceId);

  final String deviceId;

  Map<String, Object?> toJson() => {'deviceId': deviceId};

  factory DeviceCommand.fromBody(RequestBody body) =>
      DeviceCommand(body.requireString('deviceId'));
}

/// `POST /api/devices/connect` and `/api/devices/disconnect`. [deviceType]
/// is the core `DeviceType` name.
class DeviceConnectRequest {
  const DeviceConnectRequest({
    required this.deviceType,
    required this.deviceId,
  });

  final String deviceType;
  final String deviceId;

  Map<String, Object?> toJson() => {
    'deviceType': deviceType,
    'deviceId': deviceId,
  };

  factory DeviceConnectRequest.fromBody(RequestBody body) {
    final deviceId = body.requireString('deviceId');
    return DeviceConnectRequest(
      deviceType: body.requireString('deviceType'),
      deviceId: deviceId,
    );
  }
}

/// `POST /api/camera/expose`. [frameType] is the frame type's record word;
/// a null gain, offset or subframe edge leaves the camera's own value.
class CameraExposeRequest {
  const CameraExposeRequest({
    required this.deviceId,
    required this.exposureTime,
    required this.frameType,
    this.gain,
    this.offset,
    this.binX = 1,
    this.binY = 1,
    this.x,
    this.y,
    this.width,
    this.height,
  });

  final String deviceId;
  final double exposureTime;
  final String frameType;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final int? x;
  final int? y;
  final int? width;
  final int? height;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'exposureTime': exposureTime,
    'frameType': frameType,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'x': ?x,
    'y': ?y,
    'width': ?width,
    'height': ?height,
  };

  /// The fields a subframe needs together; none of them is a full frame.
  static const subframeFields = ['x', 'y', 'width', 'height'];

  /// [checkFrameType] refuses a frame type word the host does not know, read
  /// in its place among the fields.
  factory CameraExposeRequest.fromBody(
    RequestBody body, {
    void Function(String frameType)? checkFrameType,
  }) {
    final deviceId = body.requireString('deviceId');
    final exposureTime = body.requireDouble(
      'exposureTime',
      min: 0.001,
      max: 86400,
    );
    final frameType = body.optionalString('frameType') ?? 'light';
    checkFrameType?.call(frameType);
    final binX = body.optionalInt('binX', min: 1, max: 16) ?? 1;
    final binY = body.optionalInt('binY', min: 1, max: 16) ?? 1;
    // A partial subframe is refused, never read as a full frame.
    final supplied = subframeFields
        .where((field) => body.json[field] != null)
        .length;
    if (supplied != 0 && supplied != subframeFields.length) {
      throw BadRequestError(
        field: 'subframe',
        expected: 'x, y, width, and height together',
        message:
            'Subframe requires x, y, width, and height; omit all four for full frame',
      );
    }
    return CameraExposeRequest(
      deviceId: deviceId,
      exposureTime: exposureTime,
      frameType: frameType,
      binX: binX,
      binY: binY,
      x: body.optionalInt('x', min: 0),
      y: body.optionalInt('y', min: 0),
      width: body.optionalInt('width', min: 1),
      height: body.optionalInt('height', min: 1),
      gain: body.optionalInt('gain', min: 0),
      offset: body.optionalInt('offset', min: 0),
    );
  }
}

/// `POST /api/camera/cooling`. A null [targetTemp] keeps the set-point.
class CameraCoolingRequest {
  const CameraCoolingRequest({
    required this.deviceId,
    required this.enabled,
    this.targetTemp,
  });

  final String deviceId;
  final bool enabled;
  final double? targetTemp;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'enabled': enabled,
    'targetTemp': ?targetTemp,
  };

  factory CameraCoolingRequest.fromBody(RequestBody body) =>
      CameraCoolingRequest(
        deviceId: body.requireString('deviceId'),
        enabled: body.requireBool('enabled'),
        targetTemp: body.optionalDouble('targetTemp'),
      );
}

/// `POST /api/camera/gain`.
class CameraGainRequest {
  const CameraGainRequest({required this.deviceId, required this.gain});

  final String deviceId;
  final int gain;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'gain': gain};

  factory CameraGainRequest.fromBody(RequestBody body) => CameraGainRequest(
    deviceId: body.requireString('deviceId'),
    gain: body.requireInt('gain', min: 0),
  );
}

/// `POST /api/camera/offset`.
class CameraOffsetRequest {
  const CameraOffsetRequest({required this.deviceId, required this.offset});

  final String deviceId;
  final int offset;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'offset': offset};

  factory CameraOffsetRequest.fromBody(RequestBody body) => CameraOffsetRequest(
    deviceId: body.requireString('deviceId'),
    offset: body.requireInt('offset', min: 0),
  );
}

/// `POST /api/camera/retained-captures/retrieve`: [location] names the
/// capture the camera kept.
class RetainedCaptureRequest {
  const RetainedCaptureRequest({
    required this.deviceId,
    required this.location,
  });

  final String deviceId;
  final String location;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'location': location};

  factory RetainedCaptureRequest.fromBody(RequestBody body) =>
      RetainedCaptureRequest(
        deviceId: body.requireString('deviceId'),
        location: body.requireString('location'),
      );
}

/// The answer to [RetainedCaptureRequest]: where the host saved the file.
class RetainedCaptureSaved {
  const RetainedCaptureSaved({required this.savedTo});

  final String savedTo;

  Map<String, Object?> toJson() => {'status': 'ok', 'savedTo': savedTo};

  factory RetainedCaptureSaved.fromJson(Map<String, dynamic> json) =>
      RetainedCaptureSaved(
        savedTo: requiredString(json, 'savedTo', 'retained capture saved'),
      );
}

/// `POST /api/camera/warm-up`.
class CameraWarmUpRequest {
  const CameraWarmUpRequest({required this.ratePerMin});

  final double ratePerMin;

  Map<String, Object?> toJson() => {'ratePerMin': ratePerMin};

  /// An empty body warms at 2 degrees a minute.
  factory CameraWarmUpRequest.fromBody(RequestBody body) {
    final rate = body.optionalDouble('ratePerMin') ?? 2.0;
    if (rate <= 0) {
      throw BadRequestError(
        field: 'ratePerMin',
        expected: 'finite positive number',
      );
    }
    return CameraWarmUpRequest(ratePerMin: rate);
  }
}

/// `POST /api/camera/warm-up/cancel`. [restorePriorSetting] puts the cooler
/// back to the set-point it held before the warm-up.
class CameraWarmUpCancelRequest {
  const CameraWarmUpCancelRequest({required this.restorePriorSetting});

  final bool restorePriorSetting;

  Map<String, Object?> toJson() => {'restorePriorSetting': restorePriorSetting};

  /// An empty body puts the prior cooler setting back.
  factory CameraWarmUpCancelRequest.fromBody(RequestBody body) =>
      CameraWarmUpCancelRequest(
        restorePriorSetting: body.optionalBool('restorePriorSetting') ?? true,
      );
}

/// Whether the host is warming the camera: the `GET /api/camera/warm-up`
/// answer, and with the [outcome] word of the start the
/// `POST /api/camera/warm-up` answer.
class CameraWarmUpState {
  const CameraWarmUpState({required this.warming, this.outcome});

  final bool warming;
  final String? outcome;

  Map<String, Object?> toJson() => {'outcome': ?outcome, 'warming': warming};

  factory CameraWarmUpState.fromJson(Map<String, dynamic> json) {
    const row = 'camera warm-up';
    return CameraWarmUpState(
      warming: requiredBool(json, 'warming', row),
      outcome: optionalString(json, 'outcome', row),
    );
  }
}

/// `POST /api/mount/slew`: J2000 [ra] hours and [dec] degrees.
/// [guiderSilentOk] lets the move go ahead when the guider does not answer.
class MountSlewRequest {
  const MountSlewRequest({
    required this.deviceId,
    required this.ra,
    required this.dec,
    required this.guiderSilentOk,
  });

  final String deviceId;
  final double ra;
  final double dec;
  final bool guiderSilentOk;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'ra': ra,
    'dec': dec,
    guiderSilentOkKey: guiderSilentOk,
  };

  /// The body key a mount move carries its guider choice under.
  static const guiderSilentOkKey = 'guiderSilentOk';

  factory MountSlewRequest.fromBody(RequestBody body) => MountSlewRequest(
    deviceId: body.requireString('deviceId'),
    ra: body.requireDouble('ra', min: 0, max: 24),
    dec: body.requireDouble('dec', min: -90, max: 90),
    guiderSilentOk:
        body.optionalBool(MountSlewRequest.guiderSilentOkKey) ?? false,
  );
}

/// `POST /api/mount/slew-alt-az`.
class MountSlewAltAzRequest {
  const MountSlewAltAzRequest({
    required this.deviceId,
    required this.altitude,
    required this.azimuth,
    required this.guiderSilentOk,
  });

  final String deviceId;
  final double altitude;
  final double azimuth;
  final bool guiderSilentOk;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'altitude': altitude,
    'azimuth': azimuth,
    MountSlewRequest.guiderSilentOkKey: guiderSilentOk,
  };

  factory MountSlewAltAzRequest.fromBody(RequestBody body) =>
      MountSlewAltAzRequest(
        deviceId: body.requireString('deviceId'),
        altitude: body.requireDouble('altitude', min: -90, max: 90),
        azimuth: body.requireDouble('azimuth', min: 0, max: 360),
        guiderSilentOk:
            body.optionalBool(MountSlewRequest.guiderSilentOkKey) ?? false,
      );
}

/// `POST /api/mount/sync`.
class MountSyncRequest {
  const MountSyncRequest({
    required this.deviceId,
    required this.ra,
    required this.dec,
  });

  final String deviceId;
  final double ra;
  final double dec;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'ra': ra, 'dec': dec};

  factory MountSyncRequest.fromBody(RequestBody body) => MountSyncRequest(
    deviceId: body.requireString('deviceId'),
    ra: body.requireDouble('ra', min: 0, max: 24),
    dec: body.requireDouble('dec', min: -90, max: 90),
  );
}

/// `POST /api/mount/park`. [forSafety] marks a park a safety rule asked for.
class MountParkRequest {
  const MountParkRequest({required this.deviceId, required this.forSafety});

  final String deviceId;
  final bool forSafety;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'forSafety': forSafety,
  };

  factory MountParkRequest.fromBody(RequestBody body) => MountParkRequest(
    deviceId: body.requireString('deviceId'),
    forSafety: body.optionalBool('forSafety') ?? false,
  );
}

/// `POST /api/mount/tracking`.
class MountTrackingRequest {
  const MountTrackingRequest({required this.deviceId, required this.enabled});

  final String deviceId;
  final bool enabled;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'enabled': enabled};

  factory MountTrackingRequest.fromBody(RequestBody body) =>
      MountTrackingRequest(
        deviceId: body.requireString('deviceId'),
        enabled: body.requireBool('enabled'),
      );
}

/// `POST /api/mount/set-tracking-rate`: the driver's rate index.
class MountTrackingRateRequest {
  const MountTrackingRateRequest({required this.deviceId, required this.rate});

  final String deviceId;
  final int rate;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'rate': rate};

  factory MountTrackingRateRequest.fromBody(RequestBody body) =>
      MountTrackingRateRequest(
        deviceId: body.requireString('deviceId'),
        rate: body.requireInt('rate', min: 0, max: 3),
      );
}

/// `POST /api/mount/pulse-guide`.
class MountPulseGuideRequest {
  const MountPulseGuideRequest({
    required this.deviceId,
    required this.direction,
    required this.durationMs,
  });

  final String deviceId;
  final String direction;
  final int durationMs;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'direction': direction,
    'durationMs': durationMs,
  };

  /// The directions a pulse can go, in any case.
  static const directions = {'north', 'south', 'east', 'west'};

  factory MountPulseGuideRequest.fromBody(RequestBody body) {
    final deviceId = body.requireString('deviceId');
    final direction = body.requireString('direction');
    if (!directions.contains(direction.toLowerCase())) {
      throw BadRequestError(
        field: 'direction',
        expected: 'north|south|east|west',
        message: 'direction must be north, south, east, or west',
      );
    }
    return MountPulseGuideRequest(
      deviceId: deviceId,
      direction: direction,
      durationMs: body.requireInt('durationMs', min: 1),
    );
  }
}

/// `POST /api/mount/move-axis`. [rateIndex] names the hand-pad rate the
/// [rate] came from, when there is one.
class MountMoveAxisRequest {
  const MountMoveAxisRequest({
    required this.deviceId,
    required this.axis,
    required this.rate,
    this.rateIndex,
  });

  final String deviceId;
  final int axis;
  final double rate;
  final int? rateIndex;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'axis': axis,
    'rate': rate,
    'rateIndex': ?rateIndex,
  };

  factory MountMoveAxisRequest.fromBody(RequestBody body) =>
      MountMoveAxisRequest(
        deviceId: body.requireString('deviceId'),
        axis: body.requireInt('axis', min: 0, max: 1),
        rate: body.requireDouble('rate'),
        rateIndex: body.optionalInt('rateIndex', min: 0),
      );
}

/// `POST /api/mount/site`. Longitude is east-positive.
class MountSetSiteRequest {
  const MountSetSiteRequest({
    required this.deviceId,
    required this.latitudeDeg,
    required this.longitudeDeg,
    this.elevationM,
  });

  final String deviceId;
  final double latitudeDeg;
  final double longitudeDeg;
  final double? elevationM;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'latitudeDeg': latitudeDeg,
    'longitudeDeg': longitudeDeg,
    'elevationM': ?elevationM,
  };

  factory MountSetSiteRequest.fromBody(RequestBody body) => MountSetSiteRequest(
    deviceId: body.requireString('deviceId'),
    latitudeDeg: body.requireDouble('latitudeDeg', min: -90, max: 90),
    longitudeDeg: body.requireDouble('longitudeDeg', min: -180, max: 180),
    elevationM: body.optionalDouble('elevationM', min: -500, max: 9000),
  );
}

/// `POST /api/mount/time`.
class MountSetTimeRequest {
  const MountSetTimeRequest({
    required this.deviceId,
    required this.utcUnixSeconds,
    required this.utcOffsetHours,
  });

  final String deviceId;
  final int utcUnixSeconds;
  final double utcOffsetHours;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'utcUnixSeconds': utcUnixSeconds,
    'utcOffsetHours': utcOffsetHours,
  };

  factory MountSetTimeRequest.fromBody(RequestBody body) => MountSetTimeRequest(
    deviceId: body.requireString('deviceId'),
    utcUnixSeconds: body.requireInt('utcUnixSeconds'),
    utcOffsetHours: body.requireDouble('utcOffsetHours', min: -14, max: 14),
  );
}

/// `POST /api/mount/guard/solve`: plate-solve where the mount points.
class MountGuardSolveRequest {
  const MountGuardSolveRequest({
    required this.deviceId,
    this.cameraId,
    required this.exposureSecs,
  });

  final String deviceId;
  final String? cameraId;
  final double exposureSecs;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'cameraId': ?cameraId,
    'exposureSecs': exposureSecs,
  };

  factory MountGuardSolveRequest.fromBody(RequestBody body) =>
      MountGuardSolveRequest(
        deviceId: body.requireString('deviceId'),
        cameraId: body.optionalString('cameraId'),
        exposureSecs:
            body.optionalDouble('exposureSecs', min: 0.5, max: 60) ?? 5,
      );
}

/// `POST /api/mount/guard/recovery-sync`: J2000 coordinates.
class MountGuardRecoverySyncRequest {
  const MountGuardRecoverySyncRequest({
    required this.deviceId,
    required this.raHours,
    required this.decDegrees,
  });

  final String deviceId;
  final double raHours;
  final double decDegrees;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'raHours': raHours,
    'decDegrees': decDegrees,
  };

  factory MountGuardRecoverySyncRequest.fromBody(RequestBody body) =>
      MountGuardRecoverySyncRequest(
        deviceId: body.requireString('deviceId'),
        raHours: body.requireDouble('raHours', min: 0, max: 24),
        decDegrees: body.requireDouble('decDegrees', min: -90, max: 90),
      );
}

/// An absolute position: `POST /api/focuser/move-to` (steps) and
/// `POST /api/filter-wheel/position` (slot).
class DevicePositionRequest {
  const DevicePositionRequest({required this.deviceId, required this.position});

  final String deviceId;
  final int position;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'position': position};

  factory DevicePositionRequest.fromBody(RequestBody body) =>
      DevicePositionRequest(
        deviceId: body.requireString('deviceId'),
        position: body.requireInt('position', min: 0),
      );
}

/// `POST /api/focuser/move-relative`: steps from where the focuser is.
class FocuserMoveRelativeRequest {
  const FocuserMoveRelativeRequest({
    required this.deviceId,
    required this.delta,
  });

  final String deviceId;
  final int delta;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'delta': delta};

  factory FocuserMoveRelativeRequest.fromBody(RequestBody body) =>
      FocuserMoveRelativeRequest(
        deviceId: body.requireString('deviceId'),
        delta: body.requireInt('delta'),
      );
}

/// `POST /api/focuser/backlash-calibration/start`. [config] is the
/// calibration config JSON the native side reads.
class BacklashCalibrationStartRequest {
  const BacklashCalibrationStartRequest({
    required this.deviceId,
    required this.cameraId,
    required this.config,
  });

  final String deviceId;
  final String cameraId;
  final String config;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'cameraId': cameraId,
    'config': config,
  };

  factory BacklashCalibrationStartRequest.fromBody(RequestBody body) =>
      BacklashCalibrationStartRequest(
        deviceId: body.requireString('deviceId'),
        cameraId: body.requireString('cameraId'),
        config: backlashConfigOf(body),
      );

  /// The calibration config as the JSON text native reads: an object or its
  /// text, `{}` (native's defaults) when absent. It is passed through, not
  /// checked field by field: every default and bound lives in the native
  /// routine.
  static String backlashConfigOf(RequestBody body) {
    final config = body.json['config'];
    if (config == null) return '{}';
    if (config is String) return config;
    if (config is Map) return jsonEncode(config);
    throw BadRequestError(
      field: 'config',
      expected: 'a JSON object or a JSON string',
      message: 'Calibration config must be a JSON object or a JSON string',
    );
  }
}

/// `POST /api/focuser/backlash-calibration/plan`.
class BacklashCalibrationPlanRequest {
  const BacklashCalibrationPlanRequest({
    required this.config,
    required this.centerPosition,
  });

  final String config;
  final int centerPosition;

  Map<String, Object?> toJson() => {
    'config': config,
    'centerPosition': centerPosition,
  };

  factory BacklashCalibrationPlanRequest.fromBody(RequestBody body) =>
      BacklashCalibrationPlanRequest(
        centerPosition: body.requireInt('centerPosition', min: 0),
        config: BacklashCalibrationStartRequest.backlashConfigOf(body),
      );
}

/// The filter names of a wheel: the `GET /api/filter-wheel/names` answer
/// (with no device) and the `POST /api/filter-wheel/names` body.
class FilterWheelNames {
  const FilterWheelNames({this.deviceId, required this.names});

  final String? deviceId;
  final List<String> names;

  Map<String, Object?> toJson() => {'deviceId': ?deviceId, 'names': names};

  factory FilterWheelNames.fromJson(Map<String, dynamic> json) {
    const row = 'filter wheel names';
    return FilterWheelNames(
      deviceId: optionalString(json, 'deviceId', row),
      names: [...requiredStringList(json, 'names', row, allowEmpty: true)],
    );
  }

  /// The `POST /api/filter-wheel/names` body.
  factory FilterWheelNames.fromBody(RequestBody body) => FilterWheelNames(
    deviceId: body.requireString('deviceId'),
    names: body.requireList<String>('names'),
  );
}

/// `POST /api/filter-wheel/set-by-name`.
class FilterWheelByNameRequest {
  const FilterWheelByNameRequest({required this.deviceId, required this.name});

  final String deviceId;
  final String name;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'name': name};

  factory FilterWheelByNameRequest.fromBody(RequestBody body) =>
      FilterWheelByNameRequest(
        deviceId: body.requireString('deviceId'),
        name: body.requireString('name'),
      );
}

/// `POST /api/rotator/move-to`: sky position angle in degrees.
class RotatorMoveToRequest {
  const RotatorMoveToRequest({required this.deviceId, required this.angle});

  final String deviceId;
  final double angle;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'angle': angle};

  factory RotatorMoveToRequest.fromBody(RequestBody body) =>
      RotatorMoveToRequest(
        deviceId: body.requireString('deviceId'),
        angle: body.requireDouble('angle'),
      );
}

/// `POST /api/rotator/move-relative`: degrees from where the rotator is.
class RotatorMoveRelativeRequest {
  const RotatorMoveRelativeRequest({
    required this.deviceId,
    required this.delta,
  });

  final String deviceId;
  final double delta;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'delta': delta};

  factory RotatorMoveRelativeRequest.fromBody(RequestBody body) =>
      RotatorMoveRelativeRequest(
        deviceId: body.requireString('deviceId'),
        delta: body.requireDouble('delta'),
      );
}

/// `POST /api/rotator/set-reverse`.
class RotatorReverseRequest {
  const RotatorReverseRequest({required this.deviceId, required this.reverse});

  final String deviceId;
  final bool reverse;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'reverse': reverse};

  factory RotatorReverseRequest.fromBody(RequestBody body) =>
      RotatorReverseRequest(
        deviceId: body.requireString('deviceId'),
        reverse: body.requireBool('reverse'),
      );
}

/// `POST /api/rotator/sync`: the sky position angle the rotator is at now.
class RotatorSyncRequest {
  const RotatorSyncRequest({
    required this.deviceId,
    required this.positionAngle,
  });

  final String deviceId;
  final double positionAngle;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'positionAngle': positionAngle,
  };

  /// [positionAngle] is also read as `angle`, the move-to word.
  factory RotatorSyncRequest.fromBody(RequestBody body) {
    final deviceId = body.requireString('deviceId');
    final pa =
        body.optionalDouble('positionAngle') ?? body.optionalDouble('angle');
    if (pa == null) {
      throw BadRequestError(
        field: 'positionAngle',
        expected: 'number',
        message: "Body must include 'positionAngle' (degrees)",
      );
    }
    return RotatorSyncRequest(deviceId: deviceId, positionAngle: pa);
  }
}

/// `POST /api/dome/slew`: azimuth in degrees, 0 to under 360.
class DomeSlewRequest {
  const DomeSlewRequest({required this.deviceId, required this.azimuth});

  final String deviceId;
  final double azimuth;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'azimuth': azimuth};

  factory DomeSlewRequest.fromBody(RequestBody body) => DomeSlewRequest(
    deviceId: body.requireString('deviceId'),
    azimuth: body.requireDouble('azimuth', min: 0, max: 359.999999),
  );
}

/// `POST /api/dome/sync`: slave the dome to the mount, or stop.
class DomeSyncRequest {
  const DomeSyncRequest({required this.deviceId, required this.enable});

  final String deviceId;
  final bool enable;

  Map<String, Object?> toJson() => {'deviceId': deviceId, 'enable': enable};

  factory DomeSyncRequest.fromBody(RequestBody body) => DomeSyncRequest(
    deviceId: body.requireString('deviceId'),
    enable: body.optionalBool('enable') ?? true,
  );
}
