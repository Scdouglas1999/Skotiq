/// Bodies of the Stack & Share routes (`StackingApi.shareSelection`,
/// `StackingApi.shareRun`) whose value types are core models. A client writes
/// the run's settings with [StackAndShareConfigBody.toWireJson] and the host
/// reads them with its request validation; the host writes the run's progress
/// into its job with [StackAndShareProgressBody.toWireJson] and the client
/// reads it with [stackAndShareProgressFromWire].
library;

import 'package:skotiq_remote_protocol/codec.dart';

import '../imaging/live_stacking_models.dart';
import '../imaging/stack_and_share_models.dart';

/// The `config` object of a Stack & Share request. `stacking` is the
/// [LiveStackingConfig] in the form the live stack routes take.
extension StackAndShareConfigBody on StackAndShareConfig {
  Map<String, Object?> toWireJson() => {
    'stacking': stackingConfig.toWireJson(),
    'applyCalibration': applyCalibration,
    'autoStretch': autoStretch,
    'minQualityScore': minQualityScore,
    'rejectUnaccepted': rejectUnaccepted,
    'sensorMode': sensorMode.wireName,
    'bayerPatternOverride': bayerPatternOverride,
    'demosaicQuality': demosaicQuality.wireName,
  };
}

/// The `progressDetail` of a `stacking.stack-and-share` job. [currentFile]
/// is a file name, never a host path.
extension StackAndShareProgressBody on StackAndShareProgress {
  Map<String, Object?> toWireJson() => {
    'phase': phase.name,
    'framesTotal': framesTotal,
    'framesProcessed': framesProcessed,
    'framesRejected': framesRejected,
    'currentFile': currentFile,
  };
}

StackAndShareProgress stackAndShareProgressFromWire(Map<String, dynamic> json) {
  const row = 'stack and share progress';
  return StackAndShareProgress(
    phase: requiredEnum(json, 'phase', row, StackAndSharePhase.values),
    framesTotal: requiredInt(json, 'framesTotal', row, min: 0),
    framesProcessed: requiredInt(json, 'framesProcessed', row, min: 0),
    framesRejected: requiredInt(json, 'framesRejected', row, min: 0),
    currentFile: optionalString(json, 'currentFile', row),
  );
}
