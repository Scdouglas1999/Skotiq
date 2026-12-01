/// Bodies of the `ForensicsApi` routes: the host writes a record with
/// `toWireJson`, the network backend reads it with
/// [frameForensicsRecordFromWire].
library;

import 'package:skotiq_remote_protocol/codec.dart';

import '../forensics/frame_forensics.dart';

extension FrameForensicsRecordBody on FrameForensicsRecord {
  Map<String, Object?> toWireJson() => {
    'id': id,
    'capturedImageId': capturedImageId,
    'sessionId': sessionId,
    'sequenceRunId': sequenceRunId,
    'nodeId': nodeId,
    'frameIndex': frameIndex,
    'totalFrames': totalFrames,
    'rejectPath': rejectPath,
    'reason': reason,
    'likelyCause': likelyCause.label,
    'evidence': evidence,
    'environment': environment.toJson(),
    'hfr': hfr,
    'eccentricity': eccentricity,
    'starCount': starCount,
    'createdAtMs': createdAt.millisecondsSinceEpoch,
  };
}

FrameForensicsRecord frameForensicsRecordFromWire(Map<String, dynamic> json) {
  const row = 'frame forensics record';
  final environment = json['environment'];
  if (environment is! Map<String, dynamic>) {
    throw const FormatException('$row.environment must be an object');
  }
  return FrameForensicsRecord(
    id: requiredString(json, 'id', row),
    capturedImageId: optionalInt(json, 'capturedImageId', row, min: 1),
    sessionId: optionalString(json, 'sessionId', row),
    sequenceRunId: optionalInt(json, 'sequenceRunId', row, min: 0),
    nodeId: optionalString(json, 'nodeId', row),
    frameIndex: requiredInt(json, 'frameIndex', row, min: 0),
    totalFrames: requiredInt(json, 'totalFrames', row, min: 0),
    rejectPath: requiredString(json, 'rejectPath', row, allowEmpty: true),
    reason: requiredString(json, 'reason', row, allowEmpty: true),
    likelyCause:
        LikelyCauseExt.fromLabel(requiredString(json, 'likelyCause', row)) ??
        LikelyCause.unknown,
    evidence: requiredStringList(json, 'evidence', row, allowEmpty: true),
    environment: ForensicEnvironment.fromJson(environment),
    hfr: optionalDouble(json, 'hfr', row),
    eccentricity: optionalDouble(json, 'eccentricity', row),
    starCount: optionalInt(json, 'starCount', row, min: 0),
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      requiredInt(json, 'createdAtMs', row, min: 0),
    ),
  );
}
