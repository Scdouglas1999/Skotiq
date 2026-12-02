/// Plain request bodies of the imaging-session ownership routes.
library;

import 'request_body.dart';

/// `SessionOwnershipApi.claim`: a client claims the imaging session.
class SessionClaimRequest {
  const SessionClaimRequest({this.clientName, this.clientId});

  final String? clientName;
  final String? clientId;

  Map<String, Object?> toJson() => {
    'clientName': ?clientName,
    'clientId': ?clientId,
  };

  factory SessionClaimRequest.fromBody(RequestBody body) => SessionClaimRequest(
    clientName: body.optionalString('clientName', maxLength: 120),
    clientId: body.optionalString('clientId', maxLength: 120),
  );
}

/// `SessionOwnershipApi.takeOver`: a client takes the imaging session from
/// its owner, with the [reason] shown to them.
class SessionTakeOverRequest {
  const SessionTakeOverRequest({
    required this.reason,
    this.clientName,
    this.clientId,
  });

  final String reason;
  final String? clientName;
  final String? clientId;

  Map<String, Object?> toJson() => {
    'reason': reason,
    'clientName': ?clientName,
    'clientId': ?clientId,
  };

  factory SessionTakeOverRequest.fromBody(RequestBody body) =>
      SessionTakeOverRequest(
        reason: body.requireString('reason', maxLength: 240),
        clientName: body.optionalString('clientName', maxLength: 120),
        clientId: body.optionalString('clientId', maxLength: 120),
      );
}

/// `SessionApi.startPolarAlignment`: a three-point polar alignment run. Every
/// physical
/// value is bounded; absent, the solve timeout keeps the config default, the
/// run starts from the current position, and it completes under 30 arcseconds.
class PolarAlignmentStartRequest {
  const PolarAlignmentStartRequest({
    required this.exposureTime,
    required this.stepSize,
    required this.binning,
    required this.isNorth,
    required this.manualRotation,
    required this.rotateEast,
    this.gain,
    this.offset,
    this.solveTimeout,
    this.startFromCurrent,
    this.autoCompleteThreshold,
  });

  final double exposureTime;
  final double stepSize;
  final int binning;
  final bool isNorth;
  final bool manualRotation;
  final bool rotateEast;
  final int? gain;
  final int? offset;
  final double? solveTimeout;
  final bool? startFromCurrent;
  final double? autoCompleteThreshold;

  Map<String, Object?> toJson() => {
    'exposure_time': exposureTime,
    'step_size': stepSize,
    'binning': binning,
    'is_north': isNorth,
    'manual_rotation': manualRotation,
    'rotate_east': rotateEast,
    'gain': ?gain,
    'offset': ?offset,
    'solve_timeout': ?solveTimeout,
    'start_from_current': ?startFromCurrent,
    'auto_complete_threshold': ?autoCompleteThreshold,
  };

  factory PolarAlignmentStartRequest.fromBody(RequestBody body) =>
      PolarAlignmentStartRequest(
        exposureTime: body.requireDouble(
          'exposure_time',
          min: 0.001,
          max: 3600,
        ),
        stepSize: body.requireDouble('step_size', min: 0.001, max: 360),
        binning: body.requireInt('binning', min: 1, max: 16),
        isNorth: body.requireBool('is_north'),
        manualRotation: body.requireBool('manual_rotation'),
        rotateEast: body.requireBool('rotate_east'),
        gain: body.optionalInt('gain', min: 0),
        offset: body.optionalInt('offset', min: 0),
        solveTimeout: body.optionalDouble('solve_timeout', min: 1, max: 3600),
        startFromCurrent: body.optionalBool('start_from_current'),
        autoCompleteThreshold: body.optionalDouble(
          'auto_complete_threshold',
          min: 0.001,
          max: 3600,
        ),
      );
}

/// `SessionApi.startAllSkyPolarAlignment`: an all-sky polar alignment run,
/// every
/// physical value bounded.
class AllSkyPolarAlignmentStartRequest {
  const AllSkyPolarAlignmentStartRequest({
    required this.exposureTime,
    required this.solveTimeout,
    required this.binning,
    required this.isNorth,
    required this.acceptanceThresholdArcsec,
    required this.iterationCadenceSecs,
    this.gain,
    this.offset,
  });

  final double exposureTime;
  final double solveTimeout;
  final int binning;
  final bool isNorth;
  final double acceptanceThresholdArcsec;
  final double iterationCadenceSecs;
  final int? gain;
  final int? offset;

  Map<String, Object?> toJson() => {
    'exposure_time': exposureTime,
    'solve_timeout': solveTimeout,
    'binning': binning,
    'is_north': isNorth,
    'acceptance_threshold_arcsec': acceptanceThresholdArcsec,
    'iteration_cadence_secs': iterationCadenceSecs,
    'gain': ?gain,
    'offset': ?offset,
  };

  factory AllSkyPolarAlignmentStartRequest.fromBody(RequestBody body) =>
      AllSkyPolarAlignmentStartRequest(
        exposureTime: body.requireDouble(
          'exposure_time',
          min: 0.001,
          max: 3600,
        ),
        solveTimeout: body.requireDouble('solve_timeout', min: 1, max: 3600),
        binning: body.requireInt('binning', min: 1, max: 16),
        isNorth: body.requireBool('is_north'),
        acceptanceThresholdArcsec: body.requireDouble(
          'acceptance_threshold_arcsec',
          min: 0.001,
          max: 3600,
        ),
        iterationCadenceSecs: body.requireDouble(
          'iteration_cadence_secs',
          min: 0.1,
          max: 3600,
        ),
        gain: body.optionalInt('gain', min: 0),
        offset: body.optionalInt('offset', min: 0),
      );
}

/// `MosaicApi.joinCollaborative`: join the hub mosaic [hubMosaicId] as a
/// participant.
class MosaicJoinRequest {
  const MosaicJoinRequest({required this.hubMosaicId});

  final String hubMosaicId;

  Map<String, Object?> toJson() => {'hubMosaicId': hubMosaicId};

  factory MosaicJoinRequest.fromBody(RequestBody body) =>
      MosaicJoinRequest(hubMosaicId: body.requireString('hubMosaicId'));
}

/// `RuntimeStateApi.report`: a value this client computed for a runtime
/// [channel]. [value] is the body's value as sent; the host requires an
/// object or null.
class RuntimeReportRequest {
  const RuntimeReportRequest({
    required this.channel,
    required this.origin,
    this.value,
  });

  final String channel;
  final String origin;
  final Object? value;

  Map<String, Object?> toJson() => {
    'channel': channel,
    'value': value,
    'origin': origin,
  };

  factory RuntimeReportRequest.fromBody(RequestBody body) {
    final channel = body.requireString('channel');
    return RuntimeReportRequest(
      channel: channel,
      origin: body.requireString('origin'),
      value: body.json['value'],
    );
  }
}
