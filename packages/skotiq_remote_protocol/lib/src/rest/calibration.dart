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
