/// Request bodies of the flat wizard routes (`FlatWizardApi`). Every value
/// is checked before the host touches the camera.
///
/// Limits: an ADU up to 32-bit full scale (the wizard admits bit depths up
/// to 32); tolerance 1..25 % (the wizard's control); exposures strictly
/// positive, at most one hour, min not above max; at most
/// [flatMaxIterations] solver iterations; binning 1..4 on each axis (what
/// `BinningMode` models); at most [flatMaxFramesPerFilter] frames per filter;
/// a sequence name of at most 200 characters (the sequences table's column).
library;

import 'request_body.dart';

const double flatMaxSupportedAdu = 4294967295.0;
const double flatMaxExposureSeconds = 3600.0;
const int flatMaxIterations = 100;
const int flatMaxBinning = 4;
const int flatMaxFramesPerFilter = 1000;
const int flatMaxSequenceNameLength = 200;

/// Required, trimmed, not blank.
String _requireNonBlank(RequestBody body, String field) {
  final trimmed = body.requireString(field).trim();
  if (trimmed.isEmpty) {
    throw BadRequestError(
      field: field,
      expected: 'string',
      message: '$field must not be blank',
    );
  }
  return trimmed;
}

/// A finite target ADU above 0; [orElse] when the field is absent.
double _requireTargetAdu(RequestBody body, String field, {double? orElse}) {
  if (body.json[field] == null && orElse != null) return orElse;
  final value = body.requireDouble(field, max: flatMaxSupportedAdu);
  if (value <= 0) {
    throw BadRequestError(
      field: field,
      expected: 'number',
      message: '$field must be greater than 0',
    );
  }
  return value;
}

/// Tolerance percent, 10 when absent.
double _tolerancePercent(RequestBody body, String field) =>
    body.optionalDouble(field, min: 1, max: 25) ?? 10.0;

/// Exposure bounds, 0.001 s and 30 s when absent.
(double, double) _exposureBounds(RequestBody body) {
  final minExposure =
      body.optionalDouble('minExposure', max: flatMaxExposureSeconds) ?? 0.001;
  final maxExposure =
      body.optionalDouble('maxExposure', max: flatMaxExposureSeconds) ?? 30.0;
  if (minExposure <= 0) {
    throw BadRequestError(
      field: 'minExposure',
      expected: 'number',
      message: 'minExposure must be greater than 0',
    );
  }
  if (maxExposure <= 0) {
    throw BadRequestError(
      field: 'maxExposure',
      expected: 'number',
      message: 'maxExposure must be greater than 0',
    );
  }
  if (minExposure > maxExposure) {
    throw BadRequestError(
      field: 'maxExposure',
      expected: 'number',
      message: 'maxExposure must be >= minExposure',
    );
  }
  return (minExposure, maxExposure);
}

/// Absent means the host's own attempts setting.
int? _maxIterations(RequestBody body) =>
    body.optionalInt('maxIterations', min: 1, max: flatMaxIterations);

/// Binning, 1x1 when absent. [requireSymmetric] refuses an asymmetric pair
/// where a generated sequence could not carry it.
(int, int) _binning(RequestBody body, {bool requireSymmetric = false}) {
  final binX = body.optionalInt('binX', min: 1, max: flatMaxBinning) ?? 1;
  final binY = body.optionalInt('binY', min: 1, max: flatMaxBinning) ?? 1;
  if (requireSymmetric && binX != binY) {
    throw BadRequestError(
      field: 'binY',
      expected: 'integer',
      message:
          'binX and binY must be equal here: a generated flat sequence '
          'cannot represent asymmetric binning',
    );
  }
  return (binX, binY);
}

/// A non-empty list of trimmed, non-blank filter names, unique ignoring
/// case (a wheel cannot hold both `L` and `l`).
List<String> _requireFilterList(RequestBody body, String field) {
  final raw = body.requireList<String>(field);
  if (raw.isEmpty) {
    throw BadRequestError(
      field: field,
      expected: 'array',
      message: 'At least one filter is required',
    );
  }
  final cleaned = <String>[];
  final seen = <String>{};
  for (var i = 0; i < raw.length; i++) {
    final name = raw[i].trim();
    if (name.isEmpty) {
      throw BadRequestError(
        field: '$field[$i]',
        expected: 'string',
        message: 'Filter name must not be blank',
      );
    }
    if (!seen.add(name.toLowerCase())) {
      throw BadRequestError(
        field: '$field[$i]',
        expected: 'string',
        message: 'Duplicate filter "$name"',
      );
    }
    cleaned.add(name);
  }
  return cleaned;
}

/// The camera settings every calibrate route shares. [gain] and [offset]
/// absent fall back to the active equipment profile on the host.
class FlatCaptureFields {
  const FlatCaptureFields({
    this.binX = 1,
    this.binY = 1,
    this.gain,
    this.offset,
  });

  final int binX;
  final int binY;
  final int? gain;
  final int? offset;

  Map<String, Object?> toJson() => {
    'binX': binX,
    'binY': binY,
    'gain': ?gain,
    'offset': ?offset,
  };

  /// Reads binning, then gain and offset, after the route's own fields.
  factory FlatCaptureFields.fromBody(RequestBody body) {
    final (binX, binY) = _binning(body);
    final gain = body.optionalInt('gain', min: 0);
    return FlatCaptureFields(
      binX: binX,
      binY: binY,
      gain: gain,
      offset: body.optionalInt('offset', min: 0),
    );
  }
}

/// `FlatWizardApi.calibrateFilter`: find the flat exposure of one filter.
class FlatCalibrateRequest {
  const FlatCalibrateRequest({
    required this.deviceId,
    required this.filter,
    required this.targetAdu,
    this.tolerance = 10.0,
    this.minExposure = 0.001,
    this.maxExposure = 30.0,
    this.maxIterations,
    this.capture = const FlatCaptureFields(),
  });

  final String deviceId;
  final String filter;
  final double targetAdu;
  final double tolerance;
  final double minExposure;
  final double maxExposure;
  final int? maxIterations;
  final FlatCaptureFields capture;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'filter': filter,
    'targetAdu': targetAdu,
    'tolerance': tolerance,
    'minExposure': minExposure,
    'maxExposure': maxExposure,
    'maxIterations': ?maxIterations,
    ...capture.toJson(),
  };

  factory FlatCalibrateRequest.fromBody(RequestBody body) {
    final deviceId = _requireNonBlank(body, 'deviceId');
    final filter = _requireNonBlank(body, 'filter');
    final targetAdu = _requireTargetAdu(body, 'targetAdu');
    final tolerance = _tolerancePercent(body, 'tolerance');
    final (minExposure, maxExposure) = _exposureBounds(body);
    final maxIterations = _maxIterations(body);
    return FlatCalibrateRequest(
      deviceId: deviceId,
      filter: filter,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      maxIterations: maxIterations,
      capture: FlatCaptureFields.fromBody(body),
    );
  }
}

/// `FlatWizardApi.calibrateMultipleFilters`: find the flat exposure of each filter.
class FlatCalibrateMultiRequest {
  const FlatCalibrateMultiRequest({
    required this.deviceId,
    required this.filters,
    required this.targetAdu,
    this.tolerance = 10.0,
    this.minExposure = 0.001,
    this.maxExposure = 30.0,
    this.maxIterations,
    this.capture = const FlatCaptureFields(),
  });

  final String deviceId;
  final List<String> filters;
  final double targetAdu;
  final double tolerance;
  final double minExposure;
  final double maxExposure;
  final int? maxIterations;
  final FlatCaptureFields capture;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'filters': filters,
    'targetAdu': targetAdu,
    'tolerance': tolerance,
    'minExposure': minExposure,
    'maxExposure': maxExposure,
    'maxIterations': ?maxIterations,
    ...capture.toJson(),
  };

  factory FlatCalibrateMultiRequest.fromBody(RequestBody body) {
    final deviceId = _requireNonBlank(body, 'deviceId');
    final filters = _requireFilterList(body, 'filters');
    final targetAdu = _requireTargetAdu(body, 'targetAdu');
    final tolerance = _tolerancePercent(body, 'tolerance');
    final (minExposure, maxExposure) = _exposureBounds(body);
    final maxIterations = _maxIterations(body);
    return FlatCalibrateMultiRequest(
      deviceId: deviceId,
      filters: filters,
      targetAdu: targetAdu,
      tolerance: tolerance,
      minExposure: minExposure,
      maxExposure: maxExposure,
      maxIterations: maxIterations,
      capture: FlatCaptureFields.fromBody(body),
    );
  }
}

/// `FlatWizardApi.quickCalibrate`: [targetAdu] 30000 when absent.
class FlatQuickCalibrateRequest {
  const FlatQuickCalibrateRequest({
    required this.deviceId,
    required this.filter,
    this.targetAdu = 30000.0,
    this.tolerancePercent = 10.0,
    this.capture = const FlatCaptureFields(),
  });

  final String deviceId;
  final String filter;
  final double targetAdu;
  final double tolerancePercent;
  final FlatCaptureFields capture;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'filter': filter,
    'targetAdu': targetAdu,
    'tolerancePercent': tolerancePercent,
    ...capture.toJson(),
  };

  factory FlatQuickCalibrateRequest.fromBody(RequestBody body) {
    final deviceId = _requireNonBlank(body, 'deviceId');
    final filter = _requireNonBlank(body, 'filter');
    final targetAdu = _requireTargetAdu(body, 'targetAdu', orElse: 30000.0);
    final tolerancePercent = _tolerancePercent(body, 'tolerancePercent');
    return FlatQuickCalibrateRequest(
      deviceId: deviceId,
      filter: filter,
      targetAdu: targetAdu,
      tolerancePercent: tolerancePercent,
      capture: FlatCaptureFields.fromBody(body),
    );
  }
}

/// One filter's calibration result a sequence is generated from. A failed
/// one may carry adu 0.
class FlatCalibrationEntry {
  const FlatCalibrationEntry({
    required this.filter,
    required this.exposure,
    required this.adu,
    required this.success,
    this.iterations = 0,
    this.errorMessage,
  });

  final String filter;
  final double exposure;
  final double adu;
  final bool success;
  final int iterations;
  final String? errorMessage;

  Map<String, Object?> toJson() => {
    'filter': filter,
    'exposure': exposure,
    'adu': adu,
    'success': success,
    'iterations': iterations,
    'errorMessage': ?errorMessage,
  };
}

/// `FlatWizardApi.generateSequence`: a flat sequence from calibration
/// results. Filters are unique ignoring case; with [onlySuccessful] at
/// least one result must have succeeded.
class FlatSequenceRequest {
  const FlatSequenceRequest({
    required this.calibrations,
    required this.framesPerFilter,
    this.sequenceName = 'Flat Frame Sequence',
    this.description,
    this.binX = 1,
    this.binY = 1,
    this.gain,
    this.offset,
    this.onlySuccessful = false,
  });

  final List<FlatCalibrationEntry> calibrations;
  final int framesPerFilter;
  final String sequenceName;
  final String? description;
  final int binX;
  final int binY;
  final int? gain;
  final int? offset;
  final bool onlySuccessful;

  Map<String, Object?> toJson() => {
    'calibrations': [for (final c in calibrations) c.toJson()],
    'framesPerFilter': framesPerFilter,
    'sequenceName': sequenceName,
    'description': ?description,
    'binX': binX,
    'binY': binY,
    'gain': ?gain,
    'offset': ?offset,
    'onlySuccessful': onlySuccessful,
  };

  factory FlatSequenceRequest.fromBody(RequestBody body) {
    final calibrationsRaw = body.json['calibrations'];
    if (calibrationsRaw is! List) {
      throw BadRequestError(field: 'calibrations', expected: 'array');
    }
    if (calibrationsRaw.isEmpty) {
      throw BadRequestError(
        field: 'calibrations',
        expected: 'array',
        message: 'At least one calibration is required',
      );
    }
    final calibrations = <FlatCalibrationEntry>[];
    final seenFilters = <String>{};
    for (var i = 0; i < calibrationsRaw.length; i++) {
      final raw = calibrationsRaw[i];
      if (raw is! Map<String, dynamic>) {
        throw BadRequestError(field: 'calibrations[$i]', expected: 'object');
      }
      final entry = RequestBody(raw);
      final filter = entry.requireString('filter').trim();
      if (filter.isEmpty) {
        throw BadRequestError(
          field: 'calibrations[$i].filter',
          expected: 'string',
          message: 'Filter name must not be blank',
        );
      }
      if (!seenFilters.add(filter.toLowerCase())) {
        throw BadRequestError(
          field: 'calibrations[$i].filter',
          expected: 'string',
          message: 'Duplicate filter "$filter"',
        );
      }
      final exposure = entry.requireDouble(
        'exposure',
        max: flatMaxExposureSeconds,
      );
      if (exposure <= 0) {
        throw BadRequestError(
          field: 'calibrations[$i].exposure',
          expected: 'number',
          message: 'calibrations[$i].exposure must be greater than 0',
        );
      }
      final adu = entry.requireDouble('adu', min: 0, max: flatMaxSupportedAdu);
      final success = entry.requireBool('success');
      final iterations =
          entry.optionalInt('iterations', min: 0, max: flatMaxIterations) ?? 0;
      calibrations.add(
        FlatCalibrationEntry(
          filter: filter,
          exposure: exposure,
          adu: adu,
          success: success,
          iterations: iterations,
          errorMessage: entry.optionalString('errorMessage'),
        ),
      );
    }

    final framesPerFilter = body.requireInt(
      'framesPerFilter',
      min: 1,
      max: flatMaxFramesPerFilter,
    );
    final sequenceName = _sequenceName(body);
    final description = body.optionalString('description');
    final (binX, binY) = _binning(body, requireSymmetric: true);
    final gain = body.optionalInt('gain', min: 0);
    final offset = body.optionalInt('offset', min: 0);
    final onlySuccessful = body.optionalBool('onlySuccessful') ?? false;

    final eligible = onlySuccessful
        ? calibrations.where((c) => c.success).length
        : calibrations.length;
    if (eligible == 0) {
      throw BadRequestError(
        field: 'calibrations',
        expected: 'array',
        message: onlySuccessful
            ? 'No successful calibrations to generate a sequence from'
            : 'No calibrations to generate a sequence from',
      );
    }
    return FlatSequenceRequest(
      calibrations: calibrations,
      framesPerFilter: framesPerFilter,
      sequenceName: sequenceName,
      description: description,
      binX: binX,
      binY: binY,
      gain: gain,
      offset: offset,
      onlySuccessful: onlySuccessful,
    );
  }

  /// Absent (or empty) is the default name; a given one is trimmed and must
  /// not be blank or too long for the sequences table.
  static String _sequenceName(RequestBody body) {
    final raw = body.optionalString('sequenceName');
    if (raw == null) return 'Flat Frame Sequence';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw BadRequestError(
        field: 'sequenceName',
        expected: 'string',
        message: 'sequenceName must not be blank',
      );
    }
    if (trimmed.length > flatMaxSequenceNameLength) {
      throw BadRequestError(
        field: 'sequenceName',
        expected: 'string',
        message:
            'sequenceName exceeds maximum length of $flatMaxSequenceNameLength',
      );
    }
    return trimmed;
  }
}
