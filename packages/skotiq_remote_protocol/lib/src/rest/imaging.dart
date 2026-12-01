/// Answers of the imaging and plate-solver routes (`ImagingApi`). The host
/// writes them with `toJson`; clients read them with the `fromJson` readers.
library;

import '../wire/json_fields.dart';

/// `POST /api/plate-solve`: the job the solve runs in.
class PlateSolveStarted {
  const PlateSolveStarted({
    required this.jobId,
    required this.status,
    required this.operation,
  });

  final String jobId;

  /// The job's state word when it was queued.
  final String status;
  final String operation;

  Map<String, Object?> toJson() => {
    'jobId': jobId,
    'status': status,
    'operation': operation,
  };
}

/// `GET /api/imaging/fits-dimensions`: a host FITS file's pixel size.
class FitsDimensions {
  const FitsDimensions({required this.width, required this.height});

  final int width;
  final int height;

  Map<String, Object?> toJson() => {'width': width, 'height': height};

  factory FitsDimensions.fromJson(Map<String, dynamic> json) {
    const row = 'fits dimensions';
    return FitsDimensions(
      width: requiredInt(json, 'width', row, min: 0),
      height: requiredInt(json, 'height', row, min: 0),
    );
  }
}

/// `POST /api/plate-solver/verify`: what the solver at [path] said it is.
class PlateSolverVersion {
  const PlateSolverVersion({
    required this.path,
    required this.flavour,
    required this.versionLine,
  });

  final String path;

  /// `ASTAP`, `Astrometry.net` or `Unknown`.
  final String flavour;
  final String versionLine;

  Map<String, Object?> toJson() => {
    'path': path,
    'flavour': flavour,
    'versionLine': versionLine,
  };

  factory PlateSolverVersion.fromJson(Map<String, dynamic> json) {
    const row = 'plate solver version';
    return PlateSolverVersion(
      path: requiredString(json, 'path', row, allowEmpty: true),
      flavour: requiredString(json, 'flavour', row, allowEmpty: true),
      versionLine: requiredString(json, 'versionLine', row, allowEmpty: true),
    );
  }
}

/// `POST /api/imaging/save-fits` and `/save-fits-from-capture`: the host saved
/// the frame, at [path] when the route names where.
class FitsSaved {
  const FitsSaved({this.path});

  final String? path;

  Map<String, Object?> toJson() => {
    'status': 'saved',
    if (path != null) 'path': path,
  };

  factory FitsSaved.fromJson(Map<String, dynamic> json) =>
      FitsSaved(path: requiredString(json, 'path', 'saved fits'));
}

/// `DELETE /api/imaging/device-image/{deviceId}`.
class DeviceImageCleared {
  const DeviceImageCleared();

  Map<String, Object?> toJson() => const {'status': 'cleared'};
}

/// `POST /api/imaging/calibrate-file`: the calibrated file and the masters
/// applied to it.
class CalibratedFile {
  const CalibratedFile({
    required this.outputPath,
    this.darkUsed,
    this.flatUsed,
    this.biasUsed,
  });

  final String outputPath;
  final String? darkUsed;
  final String? flatUsed;
  final String? biasUsed;

  Map<String, Object?> toJson() => {
    'outputPath': outputPath,
    'darkApplied': darkUsed != null,
    'flatApplied': flatUsed != null,
    'biasApplied': biasUsed != null,
    'darkUsed': darkUsed,
    'flatUsed': flatUsed,
    'biasUsed': biasUsed,
  };
}
