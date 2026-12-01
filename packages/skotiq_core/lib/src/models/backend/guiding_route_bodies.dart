/// Bodies of the `GuidingApi` routes whose value types are core models: the
/// host writes them with `toJson`, the network backend reads them with the
/// matching `fromJson` function.
library;

import 'dart:convert';

import 'package:skotiq_remote_protocol/codec.dart';

import '../phd2_models.dart';

/// `GET /api/guider/star-image`. The 16-bit pixels travel as base64.
extension Phd2StarImageBody on Phd2StarImage {
  Map<String, Object?> toWireJson() => {
    'frame': frame,
    'width': width,
    'height': height,
    'starX': starX,
    'starY': starY,
    'pixels': base64Encode(pixels),
  };
}

Phd2StarImage phd2StarImageFromWire(Map<String, dynamic> json) {
  const row = 'guide star image';
  return Phd2StarImage(
    frame: requiredInt(json, 'frame', row, min: 0),
    width: requiredInt(json, 'width', row, min: 0),
    height: requiredInt(json, 'height', row, min: 0),
    starX: requiredDouble(json, 'starX', row),
    starY: requiredDouble(json, 'starY', row),
    pixels: base64Decode(requiredString(json, 'pixels', row, allowEmpty: true)),
  );
}

/// `GET /api/guider/calibration`. The guider reports no calibration time.
extension Phd2CalibrationBody on Phd2CalibrationData {
  Map<String, Object?> toWireJson() => {
    'isCalibrated': isCalibrated,
    'raAngle': rotationAngle,
    'raRate': raRate,
    'decRate': decRate,
  };
}

Phd2CalibrationData phd2CalibrationFromWire(Map<String, dynamic> json) {
  const row = 'guider calibration';
  return Phd2CalibrationData(
    isCalibrated: requiredBool(json, 'isCalibrated', row),
    rotationAngle: optionalDouble(json, 'raAngle', row),
    raRate: optionalDouble(json, 'raRate', row),
    decRate: optionalDouble(json, 'decRate', row),
  );
}
