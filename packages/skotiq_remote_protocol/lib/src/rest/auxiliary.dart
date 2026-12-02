/// Bodies of the switch and cover routes (`AuxiliaryApi`): clients encode
/// requests here and the host reads them with `fromBody` (a 400 per field);
/// the host's answers are read with the `fromJson` readers.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// One channel of a switch device as `GET /api/switch/status` reports it.
class SwitchChannelReading {
  const SwitchChannelReading({
    required this.id,
    required this.name,
    required this.isBoolean,
    required this.reading,
    required this.canWrite,
    required this.description,
    this.minValue = 0,
    this.maxValue = 1,
    this.step = 1,
  });

  final int id;
  final String name;
  final bool isBoolean;

  /// The value the device reported: 1 or 0 for an on/off channel. Null when
  /// it could not be read.
  final double? reading;

  final bool canWrite;
  final String description;

  /// The range and step of the channel; 0 to 1 in steps of 1 for an on/off
  /// one, which the wire leaves out.
  final double minValue;
  final double maxValue;
  final double step;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'type': isBoolean ? 'boolean' : 'analog',
    'value': switch (reading) {
      null => null,
      final value when isBoolean => value > 0.5,
      final value => value,
    },
    'minValue': isBoolean ? null : minValue,
    'maxValue': isBoolean ? null : maxValue,
    'step': isBoolean ? null : step,
    'canWrite': canWrite,
    'description': description,
    if (reading == null) 'readError': 'read_failed',
  };

  factory SwitchChannelReading.fromJson(Map<String, dynamic> json) {
    const row = 'switch channel';
    final type = requiredString(json, 'type', row);
    if (type != 'boolean' && type != 'analog') {
      throw FormatException('$row.type has no meaning here: $type');
    }
    final isBoolean = type == 'boolean';
    final value = json['value'];
    return SwitchChannelReading(
      id: requiredInt(json, 'id', row, min: 0),
      name: requiredString(json, 'name', row, allowEmpty: true),
      isBoolean: isBoolean,
      reading: switch (value) {
        null => null,
        bool() => value ? 1.0 : 0.0,
        _ => requiredDouble(json, 'value', row),
      },
      minValue: isBoolean ? 0 : requiredDouble(json, 'minValue', row),
      maxValue: isBoolean ? 1 : requiredDouble(json, 'maxValue', row),
      step: isBoolean ? 1 : requiredDouble(json, 'step', row),
      canWrite: requiredBool(json, 'canWrite', row),
      description: requiredString(json, 'description', row, allowEmpty: true),
    );
  }
}

/// `GET /api/switch/status?deviceId=`: one connected switch device and its
/// channels.
class SwitchDeviceStatus {
  const SwitchDeviceStatus({
    required this.deviceId,
    required this.deviceName,
    required this.switchCount,
    required this.switches,
  });

  final String deviceId;
  final String deviceName;
  final int switchCount;
  final List<SwitchChannelReading> switches;

  Map<String, Object?> toJson() => {
    'connected': true,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'switchCount': switchCount,
    'switches': [for (final channel in switches) channel.toJson()],
  };

  factory SwitchDeviceStatus.fromJson(Map<String, dynamic> json) {
    const row = 'switch status';
    final raw = json['switches'];
    if (raw is! List) {
      throw const FormatException('$row.switches must be an array');
    }
    return SwitchDeviceStatus(
      deviceId: requiredString(json, 'deviceId', row),
      deviceName: requiredString(json, 'deviceName', row, allowEmpty: true),
      switchCount: requiredInt(json, 'switchCount', row, min: 0),
      switches: [
        for (final channel in raw)
          if (channel is Map<String, dynamic>)
            SwitchChannelReading.fromJson(channel)
          else
            throw const FormatException('$row.switches holds a non-object'),
      ],
    );
  }
}

/// `POST /api/switch/set`, and its answer with `status: ok`. [value] is a
/// `bool` for an on/off channel or a `num` for an analog one.
class SwitchSetRequest {
  const SwitchSetRequest({
    required this.deviceId,
    required this.switchId,
    required this.value,
  });

  final String deviceId;
  final int switchId;
  final Object value;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'switchId': switchId,
    'value': value,
  };

  factory SwitchSetRequest.fromBody(RequestBody body) {
    final deviceId = body.requireString('deviceId');
    final switchId = body.requireInt('switchId');
    final value = body.json['value'];
    if (value == null) {
      throw BadRequestError(field: 'value', expected: 'boolean or number');
    }
    return SwitchSetRequest(
      deviceId: deviceId,
      switchId: switchId,
      value: value,
    );
  }
}

/// `POST /api/cover/brightness`.
class CoverBrightnessRequest {
  const CoverBrightnessRequest({
    required this.deviceId,
    required this.brightness,
  });

  final String deviceId;
  final int brightness;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'brightness': brightness,
  };

  factory CoverBrightnessRequest.fromBody(RequestBody body) =>
      CoverBrightnessRequest(
        deviceId: body.requireString('deviceId'),
        brightness: body.requireInt('brightness', min: 0),
      );
}

/// `POST /api/cover/calibrator-on`. A body without [brightness] lights the
/// panel at 128.
class CalibratorOnRequest {
  const CalibratorOnRequest({required this.deviceId, this.brightness = 128});

  final String deviceId;
  final int brightness;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'brightness': brightness,
  };

  factory CalibratorOnRequest.fromBody(RequestBody body) => CalibratorOnRequest(
    deviceId: body.requireString('deviceId'),
    brightness: body.optionalInt('brightness', min: 0) ?? 128,
  );
}

/// The device reports brightness as a 32-bit integer; the reader takes the
/// value as the driver gave it.
const int _i32Min = -2147483648;

/// `GET /api/cover/status?deviceId=`: one connected cover/calibrator.
/// [coverState] and [calibratorState] are the device status enum names
/// (`notPresent` when the device has no such half).
class CoverCalibratorStatusAnswer {
  const CoverCalibratorStatusAnswer({
    required this.connected,
    required this.deviceId,
    required this.deviceName,
    required this.coverState,
    required this.calibratorState,
    required this.brightness,
    required this.maxBrightness,
  });

  final bool connected;
  final String deviceId;
  final String deviceName;
  final String coverState;
  final String calibratorState;
  final int brightness;
  final int maxBrightness;

  bool get hasCover => coverState != 'notPresent';
  bool get hasCalibrator => calibratorState != 'notPresent';

  Map<String, Object?> toJson() => {
    'connected': connected,
    'deviceId': deviceId,
    'deviceName': deviceName,
    'coverState': coverState,
    'calibratorState': calibratorState,
    'brightness': brightness,
    'maxBrightness': maxBrightness,
    'hasCover': hasCover,
    'hasCalibrator': hasCalibrator,
  };

  factory CoverCalibratorStatusAnswer.fromJson(Map<String, dynamic> json) {
    const row = 'cover status';
    return CoverCalibratorStatusAnswer(
      connected: requiredBool(json, 'connected', row),
      deviceId: requiredString(json, 'deviceId', row),
      deviceName: requiredString(json, 'deviceName', row, allowEmpty: true),
      coverState: requiredString(json, 'coverState', row),
      calibratorState: requiredString(json, 'calibratorState', row),
      brightness: requiredInt(json, 'brightness', row, min: _i32Min),
      maxBrightness: requiredInt(json, 'maxBrightness', row, min: _i32Min),
    );
  }
}
