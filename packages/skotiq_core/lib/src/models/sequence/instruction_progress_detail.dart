/// What the app reads from a running step's report, the bridge's
/// `InstructionProgressDetail` (one kind per native `ProgressDetail` kind).
library;

import 'dart:convert';

import 'package:skotiq_bridge/events.dart'
    show
        InstructionProgressDetail,
        InstructionProgressDetail_ExposureAdjusted,
        InstructionProgressDetail_FlipHold,
        InstructionProgressDetail_Generic,
        InstructionProgressDetail_MeridianFlip,
        InstructionProgressDetail_TargetWaiting;

import '../meridian_flip_event.dart';
import 'adaptive_exposure_event.dart' show AdaptiveExposureReason;

extension InstructionProgressReading on InstructionProgressDetail {
  /// Whether this report is a reading of the step (frames, a sweep point, a
  /// temperature) rather than words about what holds it.
  bool get isReading => switch (this) {
    InstructionProgressDetail_Generic() ||
    InstructionProgressDetail_TargetWaiting() ||
    InstructionProgressDetail_FlipHold() => false,
    _ => true,
  };
}

extension MeridianFlipStepReport on InstructionProgressDetail_MeridianFlip {
  /// The flip step this report carries, or null when it is not one this
  /// build reads.
  MeridianFlipEvent? get flipEvent {
    try {
      return MeridianFlipEvent.fromWire(jsonDecode(eventJson));
    } on FormatException {
      return null;
    }
  }
}

extension ExposureAdjustedReport on InstructionProgressDetail_ExposureAdjusted {
  AdaptiveExposureReason get adaptiveReason =>
      AdaptiveExposureReason.fromWire(reason);
}
