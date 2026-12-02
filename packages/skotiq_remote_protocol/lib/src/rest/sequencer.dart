/// Bodies of the `/api/sequencer/*` routes (`SequencerApi`) made of plain
/// numbers and words. The host reads request bodies with its own request
/// validation; clients encode them here and decode the answers with the
/// `fromJson` readers.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// `POST /api/sequencer/skip-to-node`.
class SkipToNodeRequest {
  const SkipToNodeRequest({required this.nodeId});

  final String nodeId;

  Map<String, Object?> toJson() => {'nodeId': nodeId};

  factory SkipToNodeRequest.fromBody(RequestBody body) =>
      SkipToNodeRequest(nodeId: body.requireString('nodeId'));
}

/// `POST /api/sequencer/plugin-node-finished`: a plugin node's outcome.
class PluginNodeFinishedRequest {
  const PluginNodeFinishedRequest({
    required this.nodeId,
    required this.requestId,
    required this.success,
    this.message,
    this.structuredDetailJson,
  });

  final String nodeId;
  final String requestId;
  final bool success;
  final String? message;
  final String? structuredDetailJson;

  Map<String, Object?> toJson() => {
    'nodeId': nodeId,
    'requestId': requestId,
    'success': success,
    'message': ?message,
    'structuredDetailJson': ?structuredDetailJson,
  };

  factory PluginNodeFinishedRequest.fromBody(RequestBody body) =>
      PluginNodeFinishedRequest(
        nodeId: body.requireString('nodeId'),
        requestId: body.requireString('requestId'),
        success: body.requireBool('success'),
        message: body.optionalString('message'),
        structuredDetailJson: body.optionalString('structuredDetailJson'),
      );
}

/// `POST /api/sequencer/load`: the sequence as executor JSON.
class SequenceLoadRequest {
  const SequenceLoadRequest({required this.json});

  final String json;

  Map<String, Object?> toJson() => {'json': json};

  factory SequenceLoadRequest.fromBody(RequestBody body) =>
      SequenceLoadRequest(json: body.requireString('json'));
}

/// `POST /api/sequencer/devices`: the devices a run drives. A null id
/// leaves that role empty.
class SequencerDevicesRequest {
  const SequencerDevicesRequest({
    this.cameraId,
    this.mountId,
    this.focuserId,
    this.filterwheelId,
    this.rotatorId,
    this.filterNames,
  });

  final String? cameraId;
  final String? mountId;
  final String? focuserId;
  final String? filterwheelId;
  final String? rotatorId;
  final List<String>? filterNames;

  Map<String, Object?> toJson() => {
    'cameraId': cameraId,
    'mountId': mountId,
    'focuserId': focuserId,
    'filterwheelId': filterwheelId,
    'rotatorId': rotatorId,
    'filterNames': filterNames,
  };

  factory SequencerDevicesRequest.fromBody(RequestBody body) =>
      SequencerDevicesRequest(
        cameraId: body.optionalString('cameraId'),
        mountId: body.optionalString('mountId'),
        focuserId: body.optionalString('focuserId'),
        filterwheelId: body.optionalString('filterwheelId'),
        rotatorId: body.optionalString('rotatorId'),
        filterNames: body.optionalList<String>('filterNames'),
      );
}

/// A host folder: `POST /api/sequencer/save-path` (null clears it) and
/// `POST /api/sequencer/checkpoint/dir`.
class SequencerPathRequest {
  const SequencerPathRequest({required this.path});

  final String? path;

  Map<String, Object?> toJson() => {'path': path};

  /// The path as sent, trimmed; null when absent or blank.
  factory SequencerPathRequest.fromBody(RequestBody body) {
    final path = body.optionalString('path')?.trim();
    return SequencerPathRequest(
      path: path == null || path.isEmpty ? null : path,
    );
  }
}

/// `POST /api/sequencer/active-sequence-run-id`.
class ActiveSequenceRunRequest {
  const ActiveSequenceRunRequest({this.sequenceRunId, this.imagingSessionId});

  final int? sequenceRunId;
  final int? imagingSessionId;

  Map<String, Object?> toJson() => {
    'sequenceRunId': sequenceRunId,
    'imagingSessionId': imagingSessionId,
  };

  factory ActiveSequenceRunRequest.fromBody(RequestBody body) =>
      ActiveSequenceRunRequest(
        sequenceRunId: body.optionalInt('sequenceRunId'),
        imagingSessionId: body.optionalInt('imagingSessionId'),
      );
}

/// `POST /api/sequencer/update-pending-integration-carry-over`: seconds
/// already integrated, by target and filter.
class IntegrationCarryOverRequest {
  const IntegrationCarryOverRequest({required this.carryOver});

  final Map<String, Map<String, double>> carryOver;

  Map<String, Object?> toJson() => {'carryOver': carryOver};

  factory IntegrationCarryOverRequest.fromBody(RequestBody body) =>
      IntegrationCarryOverRequest(
        carryOver: body.optionalNestedDoubleMap('carryOver'),
      );
}

/// `POST /api/sequencer/update-cloud-motion`: the cloud-motion analyzer's
/// reading. A null field is one the analyzer has no value for.
class CloudMotionUpdate {
  const CloudMotionUpdate({
    this.currentCoverPercent,
    this.predictedArrivalMinutes,
    this.predictedOpeningMinutes,
    this.predictedOpeningDurationSecs,
    this.predictedClearSkyAlt,
    this.predictedClearSkyAz,
  });

  final double? currentCoverPercent;
  final double? predictedArrivalMinutes;
  final double? predictedOpeningMinutes;
  final double? predictedOpeningDurationSecs;
  final double? predictedClearSkyAlt;
  final double? predictedClearSkyAz;

  Map<String, Object?> toJson() => {
    'currentCoverPercent': currentCoverPercent,
    'predictedArrivalMinutes': predictedArrivalMinutes,
    'predictedOpeningMinutes': predictedOpeningMinutes,
    'predictedOpeningDurationSecs': predictedOpeningDurationSecs,
    'predictedClearSkyAlt': predictedClearSkyAlt,
    'predictedClearSkyAz': predictedClearSkyAz,
  };

  factory CloudMotionUpdate.fromBody(RequestBody body) => CloudMotionUpdate(
    currentCoverPercent: body.optionalDouble('currentCoverPercent'),
    predictedArrivalMinutes: body.optionalDouble('predictedArrivalMinutes'),
    predictedOpeningMinutes: body.optionalDouble('predictedOpeningMinutes'),
    predictedOpeningDurationSecs: body.optionalDouble(
      'predictedOpeningDurationSecs',
    ),
    predictedClearSkyAlt: body.optionalDouble('predictedClearSkyAlt'),
    predictedClearSkyAz: body.optionalDouble('predictedClearSkyAz'),
  );
}

/// `GET /api/sequencer/cloud-motion`: the analyzer's reading as the
/// executor's JSON text, or null before the first one.
class CloudMotionAnswer {
  const CloudMotionAnswer({required this.cloudMotion});

  final String? cloudMotion;

  Map<String, Object?> toJson() => {'cloudMotion': cloudMotion};

  factory CloudMotionAnswer.fromJson(Map<String, dynamic> json) {
    const row = 'cloud motion';
    if (!json.containsKey('cloudMotion')) {
      throw const FormatException('$row is missing cloudMotion');
    }
    return CloudMotionAnswer(
      cloudMotion: optionalString(json, 'cloudMotion', row, allowEmpty: true),
    );
  }
}

/// `POST /api/sequencer/update-weather-verdict`. A null [unsafeOverride]
/// leaves the verdict to the host's own weather.
class WeatherVerdictUpdate {
  const WeatherVerdictUpdate({this.unsafeOverride, required this.advisory});

  final bool? unsafeOverride;
  final bool advisory;

  Map<String, Object?> toJson() => {
    'unsafeOverride': unsafeOverride,
    'advisory': advisory,
  };

  factory WeatherVerdictUpdate.fromBody(RequestBody body) =>
      WeatherVerdictUpdate(
        unsafeOverride: body.optionalBool('unsafeOverride'),
        advisory: body.optionalBool('advisory') ?? false,
      );
}

/// `POST /api/sequencer/weather-operator-clear`: the operator vouches for
/// the sky for [durationSecs].
class WeatherOperatorClearRequest {
  const WeatherOperatorClearRequest({
    required this.durationSecs,
    required this.reason,
  });

  final int durationSecs;
  final String reason;

  Map<String, Object?> toJson() => {
    'durationSecs': durationSecs,
    'reason': reason,
  };

  /// [durationSecs] 0 ends the operator's clear; a missing reason reads as
  /// the default one.
  factory WeatherOperatorClearRequest.fromBody(RequestBody body) {
    final seconds = body.optionalInt('durationSecs', min: 0, max: 24 * 3600);
    if (seconds == null) {
      throw BadRequestError(
        field: 'durationSecs',
        expected: 'integer',
        message: 'durationSecs is required',
      );
    }
    return WeatherOperatorClearRequest(
      durationSecs: seconds,
      reason: body.optionalString('reason') ?? 'Operator says the sky is clear',
    );
  }
}

/// `POST /api/sequencer/update-sky-brightness`: magnitudes per square
/// arcsecond, or null when there is no reading.
class SkyBrightnessUpdate {
  const SkyBrightnessUpdate({required this.mag});

  final double? mag;

  Map<String, Object?> toJson() => {'mag': mag};

  factory SkyBrightnessUpdate.fromBody(RequestBody body) =>
      SkyBrightnessUpdate(mag: body.optionalDouble('mag'));
}

/// `GET /api/sequencer/recovery/current`: the recovery in progress as the
/// executor's JSON text, or null when none is.
class RecoveryContextAnswer {
  const RecoveryContextAnswer({required this.context});

  final String? context;

  Map<String, Object?> toJson() => {'context': context};

  factory RecoveryContextAnswer.fromJson(Map<String, dynamic> json) =>
      RecoveryContextAnswer(
        context: optionalString(
          json,
          'context',
          'recovery context',
          allowEmpty: true,
        ),
      );
}

/// `GET /api/sequencer/recovery/history`: the executor's JSON array text.
class RecoveryHistoryAnswer {
  const RecoveryHistoryAnswer({required this.history});

  final String history;

  Map<String, Object?> toJson() => {'history': history};

  factory RecoveryHistoryAnswer.fromJson(Map<String, dynamic> json) =>
      RecoveryHistoryAnswer(
        history:
            optionalString(
              json,
              'history',
              'recovery history',
              allowEmpty: true,
            ) ??
            '[]',
      );
}

/// `GET /api/sequencer/checkpoint/has`: whether the host holds a checkpoint.
class HasCheckpointAnswer {
  const HasCheckpointAnswer({required this.hasCheckpoint});

  final bool hasCheckpoint;

  Map<String, Object?> toJson() => {'hasCheckpoint': hasCheckpoint};

  factory HasCheckpointAnswer.fromJson(Map<String, dynamic> json) =>
      HasCheckpointAnswer(
        hasCheckpoint: requiredBool(json, 'hasCheckpoint', 'has checkpoint'),
      );
}

/// `POST /api/sequencer/meridian-flip`: a manual flip with the steps the
/// operator chose.
class MeridianFlipRequest {
  const MeridianFlipRequest({
    required this.mountId,
    this.cameraId,
    this.focuserId,
    this.coverCalibratorId,
    required this.targetName,
    required this.targetRaHours,
    required this.targetDecDegrees,
    required this.pauseGuiding,
    required this.autoCenter,
    required this.refocusAfter,
    required this.resumeGuiding,
    required this.settleTimeSecs,
  });

  final String mountId;
  final String? cameraId;
  final String? focuserId;
  final String? coverCalibratorId;
  final String targetName;
  final double targetRaHours;
  final double targetDecDegrees;
  final bool pauseGuiding;
  final bool autoCenter;
  final bool refocusAfter;
  final bool resumeGuiding;
  final double settleTimeSecs;

  Map<String, Object?> toJson() => {
    'mountId': mountId,
    'cameraId': ?cameraId,
    'focuserId': ?focuserId,
    'coverCalibratorId': ?coverCalibratorId,
    'targetName': targetName,
    'targetRaHours': targetRaHours,
    'targetDecDegrees': targetDecDegrees,
    'pauseGuiding': pauseGuiding,
    'autoCenter': autoCenter,
    'refocusAfter': refocusAfter,
    'resumeGuiding': resumeGuiding,
    'settleTimeSecs': settleTimeSecs,
  };

  /// Ids and the target name are trimmed; the mount and the target name must
  /// not be blank, and a blank optional device id reads as absent. The
  /// guiding, centering and settle options default to pause and resume
  /// guiding, re-center, no refocus, 10 s.
  factory MeridianFlipRequest.fromBody(RequestBody body) {
    final mountId = body.requireString('mountId', maxLength: 512).trim();
    final targetName = body.requireString('targetName', maxLength: 512).trim();
    if (mountId.isEmpty || targetName.isEmpty) {
      throw BadRequestError(
        field: mountId.isEmpty ? 'mountId' : 'targetName',
        expected: 'non-empty string',
        message: 'Device and target identifiers must not be blank',
      );
    }
    String? optionalDeviceId(String field) {
      final value = body.optionalString(field, maxLength: 512)?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final cameraId = optionalDeviceId('cameraId');
    final focuserId = optionalDeviceId('focuserId');
    final coverCalibratorId = optionalDeviceId('coverCalibratorId');
    final targetRaHours = body.requireDouble('targetRaHours', min: 0, max: 24);
    final targetDecDegrees = body.requireDouble(
      'targetDecDegrees',
      min: -90,
      max: 90,
    );
    final pauseGuiding = body.optionalBool('pauseGuiding') ?? true;
    final autoCenter = body.optionalBool('autoCenter') ?? true;
    final refocusAfter = body.optionalBool('refocusAfter') ?? false;
    final resumeGuiding = body.optionalBool('resumeGuiding') ?? true;
    return MeridianFlipRequest(
      mountId: mountId,
      cameraId: cameraId,
      focuserId: focuserId,
      coverCalibratorId: coverCalibratorId,
      targetName: targetName,
      targetRaHours: targetRaHours,
      targetDecDegrees: targetDecDegrees,
      pauseGuiding: pauseGuiding,
      autoCenter: autoCenter,
      refocusAfter: refocusAfter,
      resumeGuiding: resumeGuiding,
      settleTimeSecs:
          body.optionalDouble('settleTimeSecs', min: 0, max: 3600) ?? 10.0,
    );
  }
}

/// `SequencerApi.putEditorSequence`: the plan a client opens in the host's
/// editor ([sequence], read by the host's sequence reader), or with [open]
/// false a closed editor. A [databaseId] that is not a whole number is
/// ignored.
class EditorSequenceUpdate {
  const EditorSequenceUpdate({
    this.open = true,
    this.isDirty = false,
    this.sequence,
    this.databaseId,
  });

  final bool open;
  final bool isDirty;
  final Map<String, dynamic>? sequence;
  final int? databaseId;

  Map<String, Object?> toJson() => {
    'open': open,
    'sequence': ?sequence,
    'databaseId': ?databaseId,
    'isDirty': isDirty,
  };

  factory EditorSequenceUpdate.fromBody(RequestBody body) {
    final open = body.optionalBool('open') ?? true;
    final isDirty = body.optionalBool('isDirty') ?? false;
    if (!open) return EditorSequenceUpdate(open: false, isDirty: isDirty);
    final raw = body.json['sequence'];
    if (raw is! Map) {
      throw BadRequestError(field: 'sequence', expected: 'object');
    }
    final databaseId = body.json['databaseId'];
    return EditorSequenceUpdate(
      isDirty: isDirty,
      sequence: Map<String, dynamic>.from(raw),
      databaseId: databaseId is int ? databaseId : null,
    );
  }
}

/// `SequencerApi.start` from a linked client: the operator's per-target
/// carry-over choices ([handoffDecisions], target id to decision name) and
/// whether to start once without the frame history that is unavailable.
class SequencerStartRequest {
  const SequencerStartRequest({
    this.handoffDecisions = const {},
    this.ignoreUnavailableHistory = false,
  });

  final Map<int, String> handoffDecisions;
  final bool ignoreUnavailableHistory;

  Map<String, Object?> toJson() => {
    'handoffDecisions': {
      for (final entry in handoffDecisions.entries) '${entry.key}': entry.value,
    },
    'ignoreUnavailableHistory': ignoreUnavailableHistory,
  };

  /// [decisions] are the decision names the host knows; each choice must
  /// name a positive target id and one of them.
  factory SequencerStartRequest.fromBody(
    RequestBody body, {
    required Set<String> decisions,
  }) {
    final ignoreHistory =
        body.optionalBool('ignoreUnavailableHistory') ?? false;
    final handoff = <int, String>{};
    if (body.has('handoffDecisions')) {
      final choices = body.requireObject('handoffDecisions');
      for (final entry in choices.entries) {
        final targetId = int.tryParse(entry.key);
        final decision = entry.value;
        if (targetId == null ||
            targetId <= 0 ||
            decision is! String ||
            !decisions.contains(decision)) {
          throw BadRequestError(
            field: 'handoffDecisions',
            expected: 'target_id_to_handoff_decision',
            message:
                'Each handoff choice must name a target and a valid decision.',
          );
        }
        handoff[targetId] = decision;
      }
    }
    return SequencerStartRequest(
      handoffDecisions: handoff,
      ignoreUnavailableHistory: ignoreHistory,
    );
  }
}

/// `SequencerApi.loadAndStart`: the saved sequence [sequenceId] to load and
/// run.
class SequenceLoadAndStartRequest {
  const SequenceLoadAndStartRequest({required this.sequenceId});

  final int sequenceId;

  Map<String, Object?> toJson() => {'sequenceId': sequenceId};

  factory SequenceLoadAndStartRequest.fromBody(RequestBody body) =>
      SequenceLoadAndStartRequest(sequenceId: body.requireInt('sequenceId'));
}

/// `SequencerApi.resumeFromCheckpoint`: restore the checkpoint, and run it when
/// [start] is true.
class CheckpointResumeRequest {
  const CheckpointResumeRequest({this.start});

  final bool? start;

  Map<String, Object?> toJson() => {'start': ?start};

  factory CheckpointResumeRequest.fromBody(RequestBody body) =>
      CheckpointResumeRequest(start: body.optionalBool('start'));
}

/// `BackupApi.createBackup`; [autoSave] reads false when absent.
class BackupCreateRequest {
  const BackupCreateRequest({this.customPath, this.autoSave = false});

  final String? customPath;
  final bool autoSave;

  Map<String, Object?> toJson() => {
    'customPath': ?customPath,
    'autoSave': autoSave,
  };

  factory BackupCreateRequest.fromBody(RequestBody body) => BackupCreateRequest(
    customPath: body.optionalString('customPath'),
    autoSave: body.optionalBool('autoSave') ?? false,
  );
}

/// `BackupApi.restoreBackup`: restore backup [id], in the `RestoreMode` wire
/// [mode].
class BackupRestoreRequest {
  const BackupRestoreRequest({required this.id, this.mode});

  final String id;
  final String? mode;

  Map<String, Object?> toJson() => {'id': id, 'mode': ?mode};

  factory BackupRestoreRequest.fromBody(RequestBody body) =>
      BackupRestoreRequest(
        id: body.requireString('id'),
        mode: body.optionalString('mode'),
      );
}
