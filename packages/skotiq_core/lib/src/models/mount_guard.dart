/// The mount motion guard's state, as the app and linked clients see it.
///
/// The host's native guard watches the mount for motion Skotiq did not
/// command and for a reported position it can no longer trust. Both are
/// equipment safety faults: the run is paused and automatic moves are
/// refused until the operator recovers the mount.
library;

import 'package:skotiq_remote_protocol/codec.dart';

// The host's guard answer is decoded strictly: a fault shown with made-up
// values would be worse than an error.
const _context = 'mount guard';

DateTime _time(Map<String, dynamic> json, String key) => parseInstant(
  requiredString(json, key, _context, allowEmpty: true),
  offsetless: Offsetless.local,
);

/// The mount moved with no command from Skotiq.
class MountMotionFault {
  const MountMotionFault({
    required this.kind,
    required this.message,
    required this.detectedAt,
    required this.rateDegPerSec,
    required this.raHours,
    required this.decDegrees,
    required this.altitudeDegrees,
    required this.stillMoving,
    required this.stopAttempts,
    required this.runPaused,
  });

  /// `runaway`, `slewing` or `below_horizon`.
  final String kind;
  final String message;
  final DateTime detectedAt;
  final double rateDegPerSec;
  final double raHours;
  final double decDegrees;
  final double? altitudeDegrees;
  final bool stillMoving;

  /// What Skotiq sent to stop the mount, and how each command went.
  final List<String> stopAttempts;
  final bool runPaused;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'message': message,
    'detectedAt': detectedAt.toWireTime(),
    'rateDegPerSec': rateDegPerSec,
    'raHours': raHours,
    'decDegrees': decDegrees,
    'altitudeDegrees': altitudeDegrees,
    'stillMoving': stillMoving,
    'stopAttempts': stopAttempts,
    'runPaused': runPaused,
  };

  factory MountMotionFault.fromJson(Map<String, dynamic> json) =>
      MountMotionFault(
        kind: requiredString(json, 'kind', _context, allowEmpty: true),
        message: requiredString(json, 'message', _context, allowEmpty: true),
        detectedAt: _time(json, 'detectedAt'),
        rateDegPerSec: requiredDouble(json, 'rateDegPerSec', _context),
        raHours: requiredDouble(json, 'raHours', _context),
        decDegrees: requiredDouble(json, 'decDegrees', _context),
        altitudeDegrees: wireOptDouble(json, 'altitudeDegrees'),
        stillMoving: requiredBool(json, 'stillMoving', _context),
        stopAttempts: switch (json['stopAttempts']) {
          final List<dynamic> list => [for (final a in list) a.toString()],
          _ => throw const FormatException(
            'mount guard: "stopAttempts" is missing or not a list',
          ),
        },
        runPaused: requiredBool(json, 'runPaused', _context),
      );
}

/// Skotiq no longer trusts the mount's reported position.
class MountPositionUnknown {
  const MountPositionUnknown({
    required this.reason,
    required this.message,
    required this.flaggedAt,
    required this.runPaused,
  });

  final String reason;
  final String message;
  final DateTime flaggedAt;
  final bool runPaused;

  Map<String, dynamic> toJson() => {
    'reason': reason,
    'message': message,
    'flaggedAt': flaggedAt.toWireTime(),
    'runPaused': runPaused,
  };

  factory MountPositionUnknown.fromJson(Map<String, dynamic> json) =>
      MountPositionUnknown(
        reason: requiredString(json, 'reason', _context, allowEmpty: true),
        message: requiredString(json, 'message', _context, allowEmpty: true),
        flaggedAt: _time(json, 'flaggedAt'),
        runPaused: requiredBool(json, 'runPaused', _context),
      );
}

/// One mount with an open fault or an unknown position.
class MountGuardEntry {
  const MountGuardEntry({
    required this.deviceId,
    this.fault,
    this.positionUnknown,
    this.blockReason,
    this.autoRecovering = false,
  });

  final String deviceId;
  final MountMotionFault? fault;
  final MountPositionUnknown? positionUnknown;

  /// Why automatic slews, parks and homes are refused.
  final String? blockReason;
  final bool autoRecovering;

  Map<String, dynamic> toJson() => {
    'deviceId': deviceId,
    'fault': fault?.toJson(),
    'positionUnknown': positionUnknown?.toJson(),
    'blockReason': blockReason,
    'autoRecovering': autoRecovering,
  };

  factory MountGuardEntry.fromJson(Map<String, dynamic> json) {
    final fault = json['fault'];
    final lost = json['positionUnknown'];
    return MountGuardEntry(
      deviceId: requiredString(json, 'deviceId', _context, allowEmpty: true),
      fault: fault is Map<String, dynamic>
          ? MountMotionFault.fromJson(fault)
          : null,
      positionUnknown: lost is Map<String, dynamic>
          ? MountPositionUnknown.fromJson(lost)
          : null,
      blockReason: json['blockReason'] as String?,
      autoRecovering: requiredBool(json, 'autoRecovering', _context),
    );
  }
}

/// A recovery plate solve, for the operator to accept or not.
class MountGuardSolveResult {
  const MountGuardSolveResult({
    required this.raHours,
    required this.decDegrees,
    required this.mountRaHours,
    required this.mountDecDegrees,
    required this.separationDegrees,
  });

  /// The solved position, J2000.
  final double raHours;
  final double decDegrees;

  /// Where the mount says it points.
  final double mountRaHours;
  final double mountDecDegrees;
  final double separationDegrees;

  Map<String, dynamic> toJson() => {
    'raHours': raHours,
    'decDegrees': decDegrees,
    'mountRaHours': mountRaHours,
    'mountDecDegrees': mountDecDegrees,
    'separationDegrees': separationDegrees,
  };

  factory MountGuardSolveResult.fromJson(Map<String, dynamic> json) =>
      MountGuardSolveResult(
        raHours: requiredDouble(json, 'raHours', _context),
        decDegrees: requiredDouble(json, 'decDegrees', _context),
        mountRaHours: requiredDouble(json, 'mountRaHours', _context),
        mountDecDegrees: requiredDouble(json, 'mountDecDegrees', _context),
        separationDegrees: requiredDouble(json, 'separationDegrees', _context),
      );
}
