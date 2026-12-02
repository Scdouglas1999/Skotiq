/// Plain request bodies of the calibration routes (`CalibrationApi`).
library;

import 'package:path/path.dart' as p;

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

/// One group of the dark library: frames of one exposure, gain, offset,
/// binning and type (dark or bias). Gain and offset are absent for a camera
/// without those controls.
class DarkGroupFields {
  const DarkGroupFields({
    required this.exposureTime,
    this.gain,
    this.offset,
    required this.binX,
    required this.binY,
    this.frameType = 'dark',
  });

  final double exposureTime;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final String frameType;

  Map<String, Object?> toJson() => {
    'exposureTime': exposureTime,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'frameType': frameType,
  };

  factory DarkGroupFields.fromBody(RequestBody body) {
    final exposureTime = body.requireDouble('exposureTime', min: 0, max: 86400);
    final gain = body.optionalInt('gain', min: 0);
    final offset = body.optionalInt('offset', min: 0);
    final binX = body.requireInt('binX', min: 1, max: 16);
    final binY = body.requireInt('binY', min: 1, max: 16);
    final frameType = body.optionalString('frameType') ?? 'dark';
    if (frameType != 'dark' && frameType != 'bias') {
      throw BadRequestError(
        field: 'frameType',
        expected: 'one_of:dark,bias',
        message: 'Frame type must be dark or bias',
      );
    }
    return DarkGroupFields(
      exposureTime: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      frameType: frameType,
    );
  }
}

/// `CalibrationApi.createMasterDark`: a master built into [outputPath] (an
/// absolute host path) from the group's registered raw frames, or from
/// [framePaths] when given.
class CreateMasterDarkRequest {
  const CreateMasterDarkRequest({
    required this.group,
    required this.outputPath,
    this.framePaths,
  });

  final DarkGroupFields group;
  final String outputPath;
  final List<String>? framePaths;

  Map<String, Object?> toJson() => {
    ...group.toJson(),
    'outputPath': outputPath,
    'framePaths': ?framePaths,
  };

  factory CreateMasterDarkRequest.fromBody(RequestBody body) {
    final group = DarkGroupFields.fromBody(body);
    final outputPath = body.requireString('outputPath', maxLength: 4096);
    if (!p.isAbsolute(outputPath)) {
      throw BadRequestError(
        field: 'outputPath',
        expected: 'absolute_path',
        message: 'Master-dark output path must be absolute on the imaging host',
      );
    }
    final rawPaths = body.json['framePaths'];
    if (rawPaths != null &&
        (rawPaths is! List || rawPaths.any((p) => p is! String))) {
      throw BadRequestError(field: 'framePaths', expected: 'array_of_strings');
    }
    return CreateMasterDarkRequest(
      group: group,
      outputPath: outputPath,
      framePaths: (rawPaths as List?)?.cast<String>(),
    );
  }
}

/// `CalibrationApi.deleteDarkGroup`: the group's entries leave the library;
/// [deleteFiles] removes their files too.
class DeleteDarkGroupRequest {
  const DeleteDarkGroupRequest({required this.group, this.deleteFiles = false});

  final DarkGroupFields group;
  final bool deleteFiles;

  Map<String, Object?> toJson() => {
    ...group.toJson(),
    'deleteFiles': deleteFiles,
  };

  factory DeleteDarkGroupRequest.fromBody(RequestBody body) =>
      DeleteDarkGroupRequest(
        group: DarkGroupFields.fromBody(body),
        deleteFiles: body.optionalBool('deleteFiles') ?? false,
      );
}

/// `CalibrationApi.findMatchingDark`: the capture a library dark is sought
/// for. Binning reads 1 and the frame type `dark` when absent. [tolerances]
/// widen the host's own match tolerances for this request.
class FindMatchingDarkRequest {
  const FindMatchingDarkRequest({
    required this.exposureDuration,
    this.gain,
    this.offset,
    this.binX = 1,
    this.binY = 1,
    this.sensorTempC,
    this.frameType = 'dark',
    this.tolerances,
  });

  final double exposureDuration;
  final int? gain;
  final int? offset;
  final int binX;
  final int binY;
  final double? sensorTempC;
  final String frameType;
  final DarkMatchTolerancesFields? tolerances;

  Map<String, Object?> toJson() => {
    'exposureDuration': exposureDuration,
    'gain': ?gain,
    'offset': ?offset,
    'binX': binX,
    'binY': binY,
    'sensorTempC': ?sensorTempC,
    'frameType': frameType,
    'tolerances': ?tolerances?.toJson(),
  };

  factory FindMatchingDarkRequest.fromBody(RequestBody body) {
    final exposureDuration = body.requireDouble('exposureDuration', min: 0);
    final gain = body.optionalInt('gain');
    final offset = body.optionalInt('offset');
    final binX = body.optionalInt('binX', min: 1) ?? 1;
    final binY = body.optionalInt('binY', min: 1) ?? 1;
    final sensorTempC = body.optionalDouble('sensorTempC');
    final frameType = body.optionalString('frameType') ?? 'dark';
    final tolerances = body.optionalObject('tolerances');
    return FindMatchingDarkRequest(
      exposureDuration: exposureDuration,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      sensorTempC: sensorTempC,
      frameType: frameType,
      tolerances: tolerances == null
          ? null
          : DarkMatchTolerancesFields.fromBody(RequestBody(tolerances)),
    );
  }
}

/// The match tolerances a dark search asks for: an absolute exposure
/// tolerance, or one relative to the exposure ([exposureSecondsRatio]), and
/// a temperature tolerance. An absent one keeps the host's own.
class DarkMatchTolerancesFields {
  const DarkMatchTolerancesFields({
    this.exposureSecondsRatio,
    this.exposureSeconds,
    this.temperatureCelsius,
  });

  final double? exposureSecondsRatio;
  final double? exposureSeconds;
  final double? temperatureCelsius;

  Map<String, Object?> toJson() => {
    'exposureSecondsRatio': ?exposureSecondsRatio,
    'exposureSeconds': ?exposureSeconds,
    'temperatureCelsius': ?temperatureCelsius,
  };

  factory DarkMatchTolerancesFields.fromBody(RequestBody body) {
    final ratio = body.optionalDouble('exposureSecondsRatio');
    final seconds = body.optionalDouble('exposureSeconds');
    return DarkMatchTolerancesFields(
      exposureSecondsRatio: ratio,
      exposureSeconds: seconds,
      temperatureCelsius: body.optionalDouble('temperatureCelsius'),
    );
  }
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
