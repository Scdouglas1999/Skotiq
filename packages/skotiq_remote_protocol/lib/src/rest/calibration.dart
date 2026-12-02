/// Plain request bodies of the calibration routes (`CalibrationApi`).
library;

import 'request_body.dart';

/// `POST /api/calibration/darks/settings`: the settings to change; at
/// least one.
class DarkLibrarySettingsUpdate {
  const DarkLibrarySettingsUpdate({
    this.autoCalibrate,
    this.temperatureTolerance,
  });

  final bool? autoCalibrate;

  /// Degrees C a dark may differ from the light.
  final double? temperatureTolerance;

  Map<String, Object?> toJson() => {
    'autoCalibrate': ?autoCalibrate,
    'temperatureTolerance': ?temperatureTolerance,
  };

  factory DarkLibrarySettingsUpdate.fromBody(RequestBody body) {
    final autoCalibrate = body.optionalBool('autoCalibrate');
    final temperature = body.optionalDouble(
      'temperatureTolerance',
      min: 0,
      max: 20,
    );
    if (autoCalibrate == null && temperature == null) {
      throw BadRequestError(
        field: 'body',
        expected: 'autoCalibrate_or_temperatureTolerance',
        message: 'At least one dark-library setting is required',
      );
    }
    return DarkLibrarySettingsUpdate(
      autoCalibrate: autoCalibrate,
      temperatureTolerance: temperature,
    );
  }
}

/// `POST /api/calibration/darks/clear`. [deleteFiles] removes the
/// frames from disk as well as from the library.
class DarkLibraryClearRequest {
  const DarkLibraryClearRequest({this.deleteFiles = false});

  final bool deleteFiles;

  Map<String, Object?> toJson() => {'deleteFiles': deleteFiles};

  factory DarkLibraryClearRequest.fromBody(RequestBody body) =>
      DarkLibraryClearRequest(
        deleteFiles: body.optionalBool('deleteFiles') ?? false,
      );
}

/// `CalibrationApi.registerDark`: a dark (or bias, [frameType]) frame or master
/// on the host's disk, added to the library. Binning reads 1 when absent.
class DarkRegisterRequest {
  const DarkRegisterRequest({
    required this.filePath,
    required this.exposureDuration,
    this.gain,
    this.offset,
    this.binX = 1,
    this.binY = 1,
    this.sensorTempC,
    this.frameType = 'dark',
    this.frameCount,
    this.masterPath,
    this.width,
    this.height,
  });

  final String filePath;
  final double exposureDuration;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final double? sensorTempC;
  final String frameType;
  final int? frameCount;
  final String? masterPath;
  final int? width;
  final int? height;

  Map<String, Object?> toJson() => {
    'filePath': filePath,
    'exposureDuration': exposureDuration,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'sensorTempC': ?sensorTempC,
    'frameType': frameType,
    'frameCount': ?frameCount,
    'masterPath': ?masterPath,
    'width': ?width,
    'height': ?height,
  };

  factory DarkRegisterRequest.fromBody(RequestBody body) => DarkRegisterRequest(
    filePath: body.requireString('filePath'),
    exposureDuration: body.requireDouble('exposureDuration', min: 0),
    gain: body.optionalInt('gain'),
    offset: body.optionalInt('offset'),
    binX: body.optionalInt('binX', min: 1) ?? 1,
    binY: body.optionalInt('binY', min: 1) ?? 1,
    sensorTempC: body.optionalDouble('sensorTempC'),
    frameType: body.optionalString('frameType') ?? 'dark',
    frameCount: body.optionalInt('frameCount'),
    masterPath: body.optionalString('masterPath'),
    width: body.optionalInt('width'),
    height: body.optionalInt('height'),
  );
}

/// `CalibrationApi.matchDark`: the light frame a master dark is sought for.
/// Binning reads 1 when absent.
class DarkMatchRequest {
  const DarkMatchRequest({
    required this.exposureTime,
    this.gain,
    this.offset,
    this.binX = 1,
    this.binY = 1,
    this.temperature,
  });

  final double exposureTime;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final double? temperature;

  Map<String, Object?> toJson() => {
    'exposureTime': exposureTime,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'temperature': ?temperature,
  };

  factory DarkMatchRequest.fromBody(RequestBody body) => DarkMatchRequest(
    exposureTime: body.requireDouble('exposureTime', min: 0),
    gain: body.optionalInt('gain'),
    offset: body.optionalInt('offset'),
    binX: body.optionalInt('binX', min: 1) ?? 1,
    binY: body.optionalInt('binY', min: 1) ?? 1,
    temperature: body.optionalDouble('temperature'),
  );
}

/// `CalibrationApi.matchFlat`: the light frame a live flat is sought for.
/// Binning reads 1 when absent.
class FlatMatchRequest {
  const FlatMatchRequest({
    this.filter,
    this.gain,
    this.offset,
    this.binX = 1,
    this.binY = 1,
    this.temperature,
  });

  final String? filter;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final double? temperature;

  Map<String, Object?> toJson() => {
    'filter': ?filter,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'temperature': ?temperature,
  };

  factory FlatMatchRequest.fromBody(RequestBody body) => FlatMatchRequest(
    filter: body.optionalString('filter'),
    gain: body.optionalInt('gain'),
    offset: body.optionalInt('offset'),
    binX: body.optionalInt('binX', min: 1) ?? 1,
    binY: body.optionalInt('binY', min: 1) ?? 1,
    temperature: body.optionalDouble('temperature'),
  );
}

/// `CalibrationApi.clearDefectMap`: clearing the defect map of one camera,
/// sensor size and temperature.
class DefectMapClearRequest {
  const DefectMapClearRequest({
    required this.cameraId,
    required this.width,
    required this.height,
    required this.sensorTemperatureCelsius,
  });

  final String cameraId;
  final int width;
  final int height;
  final double sensorTemperatureCelsius;

  Map<String, Object?> toJson() => {
    'cameraId': cameraId,
    'width': width,
    'height': height,
    'sensorTemperatureCelsius': sensorTemperatureCelsius,
  };

  factory DefectMapClearRequest.fromBody(RequestBody body) =>
      DefectMapClearRequest(
        cameraId: body.requireString('cameraId'),
        width: body.requireInt('width', min: 1),
        height: body.requireInt('height', min: 1),
        sensorTemperatureCelsius: body.requireDouble(
          'sensorTemperatureCelsius',
          min: -273.15,
          max: 100,
        ),
      );
}

/// `CalibrationApi.registerDefectMap`: a defect map built elsewhere: [bitmap]
/// is the base64 defect bitmap.
class DefectMapRegisterRequest {
  const DefectMapRegisterRequest({
    required this.cameraId,
    required this.width,
    required this.height,
    required this.temperatureBucketDecicelsius,
    required this.defectCount,
    this.sourceFilePath,
    required this.bitmap,
  });

  final String cameraId;
  final int width;
  final int height;
  final int temperatureBucketDecicelsius;
  final int defectCount;
  final String? sourceFilePath;
  final String bitmap;

  Map<String, Object?> toJson() => {
    'cameraId': cameraId,
    'width': width,
    'height': height,
    'temperatureBucketDecicelsius': temperatureBucketDecicelsius,
    'defectCount': defectCount,
    'sourceFilePath': ?sourceFilePath,
    'bitmap': bitmap,
  };

  factory DefectMapRegisterRequest.fromBody(RequestBody body) =>
      DefectMapRegisterRequest(
        cameraId: body.requireString('cameraId'),
        width: body.requireInt('width', min: 1),
        height: body.requireInt('height', min: 1),
        temperatureBucketDecicelsius: body.requireInt(
          'temperatureBucketDecicelsius',
        ),
        defectCount: body.requireInt('defectCount', min: 0),
        sourceFilePath: body.optionalString('sourceFilePath'),
        bitmap: body.requireString('bitmap'),
      );
}

/// `CalibrationApi.buildDefectMap`: building a defect map from dark frames:
/// [darkFramePaths], or every dark in [darkFramesDirectory].
class DefectMapBuildRequest {
  const DefectMapBuildRequest({
    required this.cameraId,
    required this.sensorTemperatureCelsius,
    this.darkFramePaths,
    this.darkFramesDirectory,
  });

  final String cameraId;
  final double sensorTemperatureCelsius;
  final List<String>? darkFramePaths;
  final String? darkFramesDirectory;

  Map<String, Object?> toJson() => {
    'cameraId': cameraId,
    'sensorTemperatureCelsius': sensorTemperatureCelsius,
    'darkFramePaths': ?darkFramePaths,
    'darkFramesDirectory': ?darkFramesDirectory,
  };

  factory DefectMapBuildRequest.fromBody(RequestBody body) =>
      DefectMapBuildRequest(
        cameraId: body.requireString('cameraId'),
        sensorTemperatureCelsius: body.requireDouble(
          'sensorTemperatureCelsius',
        ),
        darkFramePaths: body.optionalList<String>('darkFramePaths'),
        darkFramesDirectory: body.optionalString('darkFramesDirectory'),
      );
}

/// `CalibrationApi.startEndOfNight`: start the end-of-night calibration;
/// with [retake] it also takes the sets the library already holds (the
/// host reads false when absent).
class EndOfNightStartRequest {
  const EndOfNightStartRequest({this.retake});

  final bool? retake;

  Map<String, Object?> toJson() => {'retake': ?retake};

  factory EndOfNightStartRequest.fromBody(RequestBody body) =>
      EndOfNightStartRequest(retake: body.optionalBool('retake'));
}
