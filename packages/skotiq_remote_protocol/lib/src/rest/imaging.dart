/// Answers of the imaging and plate-solver routes (`ImagingApi`). The host
/// writes them with `toJson`; clients read them with the `fromJson` readers.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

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

  factory PlateSolveStarted.fromJson(Map<String, dynamic> json) {
    const row = 'plate solve start';
    return PlateSolveStarted(
      jobId: requiredString(json, 'jobId', row),
      status: requiredString(json, 'status', row),
      operation: requiredString(json, 'operation', row),
    );
  }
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

/// `ImagingApi.plateSolve`: solving the image at [imagePath] on the host, near
/// [ra] degrees, [dec] degrees when given, searching [fov] degrees.
class PlateSolveRequest {
  const PlateSolveRequest({
    required this.imagePath,
    this.ra,
    this.dec,
    this.fov,
    this.timeoutSeconds,
  });

  final String imagePath;
  final double? ra;
  final double? dec;
  final double? fov;
  final int? timeoutSeconds;

  Map<String, Object?> toJson() => {
    'imagePath': imagePath,
    'ra': ?ra,
    'dec': ?dec,
    'fov': ?fov,
    'timeoutSeconds': ?timeoutSeconds,
  };

  factory PlateSolveRequest.fromBody(RequestBody body) => PlateSolveRequest(
    imagePath: body.requireString('imagePath'),
    ra: body.optionalDouble('ra', min: 0, max: 360),
    dec: body.optionalDouble('dec', min: -90, max: 90),
    fov: body.optionalDouble('fov', min: 0.01, max: 180),
    timeoutSeconds: body.optionalInt('timeoutSeconds', min: 1, max: 3600),
  );
}

/// `ImagingApi.verifyPlateSolver`: checking the solver program at
/// [executablePath] on the host.
class PlateSolverVerifyRequest {
  const PlateSolverVerifyRequest({required this.executablePath});

  final String executablePath;

  Map<String, Object?> toJson() => {'executablePath': executablePath};

  factory PlateSolverVerifyRequest.fromBody(RequestBody body) =>
      PlateSolverVerifyRequest(
        executablePath: body.requireString('executablePath'),
      );
}

/// `ImagingApi.setPlateSolverConfig`. An empty path is a set value ("not
/// installed"), as the GET answers it; only [solverChoice] must be given.
class PlateSolverConfigUpdate {
  const PlateSolverConfigUpdate({
    required this.astapPath,
    required this.astrometryPath,
    required this.catalogPath,
    required this.solverChoice,
  });

  final String astapPath;
  final String astrometryPath;
  final String catalogPath;
  final String solverChoice;

  Map<String, Object?> toJson() => {
    'astapPath': astapPath,
    'astrometryPath': astrometryPath,
    'catalogPath': catalogPath,
    'solverChoice': solverChoice,
  };

  factory PlateSolverConfigUpdate.fromBody(RequestBody body) =>
      PlateSolverConfigUpdate(
        astapPath: body.requireString('astapPath', allowEmpty: true),
        astrometryPath: body.requireString('astrometryPath', allowEmpty: true),
        catalogPath: body.requireString('catalogPath', allowEmpty: true),
        solverChoice: body.requireString('solverChoice'),
      );
}

/// `ImagingApi.calibrateImageFile`: the light at [lightPath] calibrated with
/// the given masters into [outputPath], all on the host.
class CalibrateFileRequest {
  const CalibrateFileRequest({
    required this.lightPath,
    this.darkPath,
    this.flatPath,
    this.biasPath,
    required this.outputPath,
  });

  final String lightPath;
  final String? darkPath;
  final String? flatPath;
  final String? biasPath;
  final String outputPath;

  Map<String, Object?> toJson() => {
    'lightPath': lightPath,
    'darkPath': ?darkPath,
    'flatPath': ?flatPath,
    'biasPath': ?biasPath,
    'outputPath': outputPath,
  };

  factory CalibrateFileRequest.fromBody(RequestBody body) =>
      CalibrateFileRequest(
        lightPath: body.requireString('lightPath'),
        darkPath: body.optionalString('darkPath'),
        flatPath: body.optionalString('flatPath'),
        biasPath: body.optionalString('biasPath'),
        outputPath: body.requireString('outputPath'),
      );
}
