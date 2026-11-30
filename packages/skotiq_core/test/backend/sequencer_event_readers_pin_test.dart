// What the run's readers take from the sequencer events a host sends: the wire
// type a web page listens for, the notification the classifier raises, the
// event log's words, a step's report and a recovery's status. Each event goes
// through the host's codec and JSON, as it does to a linked client.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart'
    show recoveryEnvelopeFromBridgeForTest;
import 'package:skotiq_core/services.dart';
import 'package:skotiq_bridge/events.dart'
    show
        InstructionProgressDetail,
        InstructionProgressDetail_Autofocus,
        InstructionProgressDetail_Center,
        InstructionProgressDetail_Exposure,
        InstructionProgressDetail_ExposureAdjusted,
        InstructionProgressDetail_Filter,
        InstructionProgressDetail_FlipHold,
        InstructionProgressDetail_MeridianFlip,
        InstructionProgressDetail_MeridianFlipRetry,
        InstructionProgressDetail_SmartExposure,
        InstructionProgressDetail_TargetWaiting,
        InstructionProgressDetail_Thermal;

typedef _Input = (String name, bridge.SequencerEvent event, EventSeverity);

const _started = '2026-11-27T03:00:00Z';
const _attempted = '2026-11-27T03:01:30Z';

bridge.SequencerEvent _step(String kind, Map<String, Object?> fields) =>
    bridge.SequencerEvent.instructionProgress(
      nodeId: 'n1',
      instruction: kind,
      progressPercent: 40,
      detail: 'words of $kind',
      report: bridge.decodeInstructionProgressDetail({'kind': kind, ...fields}),
    );

bridge.SequencerEvent _recovery(
  String stage, {
  required String phase,
  bool abortedByUser = false,
}) => switch (stage) {
  'started' => const bridge.SequencerEvent.recovery(
    stage: bridge.RecoveryStage.started(),
    snapshot: bridge.RecoverySnapshot(
      startedAtIso: _started,
      causeKind: 'GuideStarLost',
      attemptCount: 0,
      maxAttempts: 5,
      retryIntervalSecs: 30,
      maxDurationSecs: 300,
      phase: 'Waiting',
    ),
  ),
  'progress' => const bridge.SequencerEvent.recovery(
    stage: bridge.RecoveryStage.progress(),
    snapshot: bridge.RecoverySnapshot(
      startedAtIso: _started,
      causeKind: 'Custom',
      causeCustomLabel: 'Dew heater',
      lastAttemptAtIso: _attempted,
      attemptCount: 2,
      maxAttempts: 5,
      retryIntervalSecs: 30,
      maxDurationSecs: 300,
      phase: 'Attempting',
      lastError: 'still lost',
    ),
  ),
  'completed' => bridge.SequencerEvent.recovery(
    stage: const bridge.RecoveryStage.completed(),
    snapshot: bridge.RecoverySnapshot(
      startedAtIso: _started,
      causeKind: 'SlewFailed',
      lastAttemptAtIso: _attempted,
      attemptCount: 3,
      maxAttempts: 5,
      retryIntervalSecs: 30,
      maxDurationSecs: 300,
      phase: phase,
    ),
  ),
  _ => bridge.SequencerEvent.recovery(
    stage: bridge.RecoveryStage.gaveUp(abortedByUser: abortedByUser),
    snapshot: bridge.RecoverySnapshot(
      startedAtIso: _started,
      causeKind: 'DeviceDisconnected',
      lastAttemptAtIso: _attempted,
      attemptCount: 5,
      maxAttempts: 5,
      retryIntervalSecs: 30,
      maxDurationSecs: 300,
      phase: phase,
      lastError: 'camera gone',
    ),
  ),
};

List<_Input> _inputs() => [
  (
    'exposure',
    _step('Exposure', {'frame': 3, 'total': 12, 'duration_secs': 180.0}),
    EventSeverity.info,
  ),
  (
    'center',
    _step('Center', {
      'attempt': 2,
      'max_attempts': 3,
      'last_separation_arcsec': 41.5,
      'solved_ra_hours': 5.5,
      'solved_dec_degrees': -5.25,
    }),
    EventSeverity.info,
  ),
  (
    'autofocus',
    _step('Autofocus', {
      'step': 5,
      'total_steps': 9,
      'current_hfr': 2.75,
      'star_count': 41,
    }),
    EventSeverity.info,
  ),
  (
    'thermal',
    _step('Thermal', {
      'current_temp_c': -4.5,
      'target_temp_c': -10.0,
      'cooler_power_percent': null,
    }),
    EventSeverity.info,
  ),
  (
    'filter',
    _step('Filter', {'name': 'Ha', 'position': 4}),
    EventSeverity.info,
  ),
  (
    'smart exposure',
    _step('SmartExposure', {
      'current_filter': 'OIII',
      'plan_index': 1,
      'total_plans': 3,
      'frame_in_plan': 7,
      'total_frames': 20,
    }),
    EventSeverity.info,
  ),
  (
    'flip retry',
    _step('MeridianFlipRetry', {
      'failed_attempt': 2,
      'max_attempts': 4,
      'retry_in_secs': 60.0,
    }),
    EventSeverity.info,
  ),
  (
    'target waiting',
    _step('TargetWaiting', {
      'target': 'M31',
      'condition': 'altitude',
      'altitude_deg': 12.0,
      'floor_deg': 25.0,
    }),
    EventSeverity.info,
  ),
  (
    'flip hold',
    _step('FlipHold', {
      'exposure_secs': 300.0,
      'fires_in_secs': -20.0,
      'hour_angle_hours': 0.05,
      'threshold_min': 5.0,
    }),
    EventSeverity.info,
  ),
  (
    'exposure adjusted',
    _step('ExposureAdjusted', {
      'adapted_secs': 240.0,
      'nominal_secs': 300.0,
      'sky_brightness_mag': 19.2,
      'filter': 'L',
      'reason': 'adapted',
      'unchanged': false,
    }),
    EventSeverity.info,
  ),
  ('generic', _step('Generic', {}), EventSeverity.info),
  (
    'flip step',
    bridge.SequencerEvent.instructionProgress(
      nodeId: '__meridian_flip__',
      instruction: 'MeridianFlip',
      progressPercent: 0,
      detail: 'Meridian flip',
      report: bridge.InstructionProgressDetail.meridianFlip(
        eventJson: jsonEncode({
          'StepStarted': {
            'step': 'SlewingToTarget',
            'step_index': 3,
            'total_steps': 9,
          },
        }),
      ),
    ),
    EventSeverity.info,
  ),
  (
    'graded frame step',
    _step('FrameAccepted', {'frame': 1, 'total': 2}),
    EventSeverity.info,
  ),
  (
    'scheduler step',
    _step('Scheduler', {'decision_counter': 1}),
    EventSeverity.info,
  ),
  (
    'photometry step',
    _step('PhotometryFrame', {'frame': 1}),
    EventSeverity.info,
  ),
  (
    'recovery started',
    _recovery('started', phase: 'Waiting'),
    EventSeverity.critical,
  ),
  (
    'recovery progress',
    _recovery('progress', phase: 'Attempting'),
    EventSeverity.warning,
  ),
  (
    'recovery recovered',
    _recovery('completed', phase: 'Recovered'),
    EventSeverity.info,
  ),
  (
    'recovery handed to the flip',
    _recovery('completed', phase: 'Waiting'),
    EventSeverity.info,
  ),
  (
    'recovery gave up',
    _recovery('gaveUp', phase: 'GaveUp'),
    EventSeverity.critical,
  ),
  (
    'recovery aborted',
    _recovery('gaveUp', phase: 'GaveUp', abortedByUser: true),
    EventSeverity.critical,
  ),
  ('resumed', const bridge.SequencerEvent.resumed(), EventSeverity.info),
  (
    'paused',
    const bridge.SequencerEvent.paused(
      pauseCause: bridge.SequencerPauseCause.operator_,
    ),
    EventSeverity.info,
  ),
  (
    'photometry frame',
    const bridge.SequencerEvent.photometryFrame(
      nodeId: 'p1',
      targetDesignation: 'SN 2026abc',
      referenceStars: ['A', 'B'],
      frame: 4,
      total: 30,
      filter: 'V',
      exposureSecs: 60,
      airmass: 1.25,
      fwhmArcsec: 2.5,
      snr: 80,
      mjdObs: 61000.5,
      frameStartUnix: 1790000000,
      accepted: true,
      reduceLive: true,
      applyDifferential: false,
    ),
    EventSeverity.info,
  ),
  (
    'photometry cadence',
    const bridge.SequencerEvent.photometryCadenceBroken(
      nodeId: 'p1',
      frame: 5,
      total: 30,
      gapSecs: 200,
      maxGapSecs: 120,
      cadenceBreaks: 1,
    ),
    EventSeverity.warning,
  ),
  (
    'photometry summary',
    const bridge.SequencerEvent.photometrySummary(
      nodeId: 'p1',
      targetDesignation: 'SN 2026abc',
      filter: 'V',
      framesCaptured: 30,
      cadenceBreaks: 1,
      lastRejectReason: 'low SNR',
    ),
    EventSeverity.info,
  ),
];

/// The event as a linked client receives it: the host's wire form, through
/// JSON.
SkotiqEvent _received(bridge.SequencerEvent event, EventSeverity severity) {
  final (type, data) = bridge.encodeEventPayload(
    bridge.EventPayload.sequencer(event),
  );
  final json =
      jsonDecode(jsonEncode({'type': type, 'data': data}))
          as Map<String, dynamic>;
  return SkotiqEvent(
    timestamp: 1790000000000,
    severity: severity,
    category: EventCategory.sequencer,
    eventType: json['type'] as String,
    data: json['data'] as Map<String, dynamic>,
  );
}

String _report(InstructionProgressDetail report) {
  final reading = report.isReading ? 'reading' : 'words';
  final fields = switch (report) {
    InstructionProgressDetail_Exposure(
      :final frame,
      :final total,
      :final durationSecs,
    ) =>
      'Exposure $frame/$total ${durationSecs}s',
    InstructionProgressDetail_Center(
      :final attempt,
      :final maxAttempts,
      :final lastSeparationArcsec,
      :final solvedRaHours,
      :final solvedDecDegrees,
    ) =>
      'Center $attempt/$maxAttempts $lastSeparationArcsec $solvedRaHours $solvedDecDegrees',
    InstructionProgressDetail_Autofocus(
      :final step,
      :final totalSteps,
      :final currentHfr,
      :final starCount,
    ) =>
      'Autofocus $step/$totalSteps $currentHfr $starCount',
    InstructionProgressDetail_Thermal(
      :final currentTempC,
      :final targetTempC,
      :final coolerPowerPercent,
    ) =>
      'Thermal $currentTempC $targetTempC $coolerPowerPercent',
    InstructionProgressDetail_Filter(:final name, :final position) =>
      'Filter $name $position',
    InstructionProgressDetail_SmartExposure(
      :final currentFilter,
      :final planIndex,
      :final totalPlans,
      :final frameInPlan,
      :final totalFrames,
    ) =>
      'SmartExposure $currentFilter $planIndex/$totalPlans $frameInPlan/$totalFrames',
    InstructionProgressDetail_MeridianFlipRetry(
      :final failedAttempt,
      :final maxAttempts,
      :final retryInSecs,
    ) =>
      'MeridianFlipRetry $failedAttempt/$maxAttempts ${retryInSecs}s',
    InstructionProgressDetail_TargetWaiting(
      :final target,
      :final condition,
      :final altitudeDeg,
      :final floorDeg,
    ) =>
      'TargetWaiting $target $condition $altitudeDeg $floorDeg',
    InstructionProgressDetail_FlipHold(
      :final exposureSecs,
      :final firesInSecs,
      :final hourAngleHours,
      :final thresholdMin,
    ) =>
      'FlipHold $exposureSecs $firesInSecs $hourAngleHours $thresholdMin',
    final InstructionProgressDetail_ExposureAdjusted a =>
      'ExposureAdjusted ${a.adaptedSecs}/${a.nominalSecs} '
          '${a.skyBrightnessMag} ${a.filter} ${a.adaptiveReason.name} '
          '${a.unchanged}',
    final InstructionProgressDetail_MeridianFlip flip =>
      'MeridianFlip ${flip.flipEvent}',
    _ => 'Other ${bridge.encodeInstructionProgressDetail(report)['kind']}',
  };
  return '$fields ($reading)';
}

String _recoveryStatus(bridge.SkotiqEvent typed) {
  final envelope = recoveryEnvelopeFromBridgeForTest(typed);
  if (envelope == null) return 'none';
  final status = envelope.context;
  return '${envelope.kind.name} ${status.cause.displayLabel} '
      '${status.startedAt.toIso8601String()} '
      '${status.lastAttemptAt?.toIso8601String()} '
      '${status.attemptCount}/${status.maxAttempts} '
      '${status.retryIntervalSecs} ${status.maxDurationSecs} '
      '${status.phase.name} ${status.lastError} '
      'aborted=${envelope.abortedByUser}';
}

List<String> _readings(_Input input) {
  final (name, event, severity) = input;
  final wire = _received(event, severity);
  final typed = typedEventFromWire(wire);
  final classified = NotificationEventClassifier.classify(wire);
  final lines = [
    '$name: type ${wire.eventType}',
    '$name: notifies ${classified?.category.name} ${classified?.severity.name}',
    if (typed != null) ...[
      '$name: title ${bridge.skotiqEventDisplayTitle(typed)}',
      '$name: detail ${bridge.skotiqEventDisplayDetail(typed)}',
      '$name: critical ${bridge.isCriticalEvent(typed)}',
      '$name: recovery ${_recoveryStatus(typed)}',
    ] else
      '$name: not decoded',
  ];
  final step = sequencerEventOf(wire);
  if (step is bridge.SequencerEvent_InstructionProgress) {
    lines
      ..add('$name: report ${_report(step.report)}')
      ..add('$name: filter ${step.changedFilterName}');
  }
  return lines;
}

void main() {
  test('every reader takes the same from the run events a host sends', () {
    final readings = [for (final input in _inputs()) ..._readings(input)];
    expect(readings.join('\n'), _expected.join('\n'));
  });

  test('the web pages name the events they listen for', () {
    final types = bridge.eventWireTypes[bridge.EventCategory.sequencer]!;
    expect([
      for (final name in [
        'InstructionProgress',
        'RecoveryStarted',
        'RecoveryProgress',
        'RecoveryCompleted',
        'RecoveryGaveUp',
        'Resumed',
        'PhotometryFrame',
        'PhotometryCadenceBroken',
        'PhotometrySummary',
      ])
        types.contains(name),
    ], everyElement(isTrue));
  });
}

const _expected = <String>[
  "exposure: type InstructionProgress",
  "exposure: notifies null null",
  "exposure: title Instruction progress",
  "exposure: detail Exposure: words of Exposure (40%)",
  "exposure: critical false",
  "exposure: recovery none",
  "exposure: report Exposure 3/12 180.0s (reading)",
  "exposure: filter null",
  "center: type InstructionProgress",
  "center: notifies null null",
  "center: title Instruction progress",
  "center: detail Center: words of Center (40%)",
  "center: critical false",
  "center: recovery none",
  "center: report Center 2/3 41.5 5.5 -5.25 (reading)",
  "center: filter null",
  "autofocus: type InstructionProgress",
  "autofocus: notifies null null",
  "autofocus: title Instruction progress",
  "autofocus: detail Autofocus: words of Autofocus (40%)",
  "autofocus: critical false",
  "autofocus: recovery none",
  "autofocus: report Autofocus 5/9 2.75 41 (reading)",
  "autofocus: filter null",
  "thermal: type InstructionProgress",
  "thermal: notifies null null",
  "thermal: title Instruction progress",
  "thermal: detail Thermal: words of Thermal (40%)",
  "thermal: critical false",
  "thermal: recovery none",
  "thermal: report Thermal -4.5 -10.0 null (reading)",
  "thermal: filter null",
  "filter: type InstructionProgress",
  "filter: notifies null null",
  "filter: title Instruction progress",
  "filter: detail Filter: words of Filter (40%)",
  "filter: critical false",
  "filter: recovery none",
  "filter: report Filter Ha 4 (reading)",
  "filter: filter Ha",
  "smart exposure: type InstructionProgress",
  "smart exposure: notifies null null",
  "smart exposure: title Instruction progress",
  "smart exposure: detail SmartExposure: words of SmartExposure (40%)",
  "smart exposure: critical false",
  "smart exposure: recovery none",
  "smart exposure: report SmartExposure OIII 1/3 7/20 (reading)",
  "smart exposure: filter null",
  "flip retry: type InstructionProgress",
  "flip retry: notifies null null",
  "flip retry: title Instruction progress",
  "flip retry: detail MeridianFlipRetry: words of MeridianFlipRetry (40%)",
  "flip retry: critical false",
  "flip retry: recovery none",
  "flip retry: report MeridianFlipRetry 2/4 60.0s (reading)",
  "flip retry: filter null",
  "target waiting: type InstructionProgress",
  "target waiting: notifies null null",
  "target waiting: title Instruction progress",
  "target waiting: detail TargetWaiting: words of TargetWaiting (40%)",
  "target waiting: critical false",
  "target waiting: recovery none",
  "target waiting: report TargetWaiting M31 altitude 12.0 25.0 (words)",
  "target waiting: filter null",
  "flip hold: type InstructionProgress",
  "flip hold: notifies null null",
  "flip hold: title Instruction progress",
  "flip hold: detail FlipHold: words of FlipHold (40%)",
  "flip hold: critical false",
  "flip hold: recovery none",
  "flip hold: report FlipHold 300.0 -20.0 0.05 5.0 (words)",
  "flip hold: filter null",
  "exposure adjusted: type InstructionProgress",
  "exposure adjusted: notifies null null",
  "exposure adjusted: title Instruction progress",
  "exposure adjusted: detail ExposureAdjusted: words of ExposureAdjusted (40%)",
  "exposure adjusted: critical false",
  "exposure adjusted: recovery none",
  "exposure adjusted: report ExposureAdjusted 240.0/300.0 19.2 L adapted false (reading)",
  "exposure adjusted: filter null",
  "generic: type InstructionProgress",
  "generic: notifies null null",
  "generic: title Instruction progress",
  "generic: detail Generic: words of Generic (40%)",
  "generic: critical false",
  "generic: recovery none",
  "generic: report Other Generic (words)",
  "generic: filter null",
  "flip step: type InstructionProgress",
  "flip step: notifies null null",
  "flip step: title Instruction progress",
  "flip step: detail MeridianFlip: Meridian flip (0%)",
  "flip step: critical false",
  "flip step: recovery none",
  "flip step: report MeridianFlip MeridianFlipStepStarted(FlipStep.slewingToTarget, 3, 9) (reading)",
  "flip step: filter null",
  "graded frame step: type InstructionProgress",
  "graded frame step: notifies null null",
  "graded frame step: title Instruction progress",
  "graded frame step: detail FrameAccepted: words of FrameAccepted (40%)",
  "graded frame step: critical false",
  "graded frame step: recovery none",
  "graded frame step: report Other FrameAccepted (reading)",
  "graded frame step: filter null",
  "scheduler step: type InstructionProgress",
  "scheduler step: notifies null null",
  "scheduler step: title Instruction progress",
  "scheduler step: detail Scheduler: words of Scheduler (40%)",
  "scheduler step: critical false",
  "scheduler step: recovery none",
  "scheduler step: report Other Scheduler (reading)",
  "scheduler step: filter null",
  "photometry step: type InstructionProgress",
  "photometry step: notifies null null",
  "photometry step: title Instruction progress",
  "photometry step: detail PhotometryFrame: words of PhotometryFrame (40%)",
  "photometry step: critical false",
  "photometry step: recovery none",
  "photometry step: report Other PhotometryFrame (reading)",
  "photometry step: filter null",
  "recovery started: type RecoveryStarted",
  "recovery started: notifies recoveryStarted critical",
  "recovery started: title Recovery started",
  "recovery started: detail GuideStarLost (attempt 1/5)",
  "recovery started: critical true",
  "recovery started: recovery started Guide star lost 2026-11-27T03:00:00.000Z null 0/5 30.0 300.0 waiting null aborted=null",
  "recovery progress: type RecoveryProgress",
  "recovery progress: notifies null null",
  "recovery progress: title Recovery in progress",
  "recovery progress: detail Dew heater \u00b7 Attempting (3rd of 5)",
  "recovery progress: critical false",
  "recovery progress: recovery progress Dew heater 2026-11-27T03:00:00.000Z 2026-11-27T03:01:30.000Z 2/5 30.0 300.0 attempting still lost aborted=null",
  "recovery recovered: type RecoveryCompleted",
  "recovery recovered: notifies recoveryRecovered info",
  "recovery recovered: title Recovery complete",
  "recovery recovered: detail recovered from SlewFailed after 3 attempts",
  "recovery recovered: critical false",
  "recovery recovered: recovery completed Slew failed 2026-11-27T03:00:00.000Z 2026-11-27T03:01:30.000Z 3/5 30.0 300.0 recovered null aborted=null",
  "recovery handed to the flip: type RecoveryCompleted",
  "recovery handed to the flip: notifies null null",
  "recovery handed to the flip: title Recovery handed off",
  "recovery handed to the flip: detail Recovery handed to the meridian flip controller",
  "recovery handed to the flip: critical false",
  "recovery handed to the flip: recovery completed Slew failed 2026-11-27T03:00:00.000Z 2026-11-27T03:01:30.000Z 3/5 30.0 300.0 waiting null aborted=null",
  "recovery gave up: type RecoveryGaveUp",
  "recovery gave up: notifies recoveryGaveUp critical",
  "recovery gave up: title Recovery exhausted",
  "recovery gave up: detail exhausted DeviceDisconnected after 5 attempts; camera gone",
  "recovery gave up: critical true",
  "recovery gave up: recovery gaveUp Device disconnected 2026-11-27T03:00:00.000Z 2026-11-27T03:01:30.000Z 5/5 30.0 300.0 gaveUp camera gone aborted=false",
  "recovery aborted: type RecoveryGaveUp",
  "recovery aborted: notifies recoveryGaveUp critical",
  "recovery aborted: title Recovery aborted",
  "recovery aborted: detail operator aborted DeviceDisconnected after 5 attempts",
  "recovery aborted: critical true",
  "recovery aborted: recovery gaveUp Device disconnected 2026-11-27T03:00:00.000Z 2026-11-27T03:01:30.000Z 5/5 30.0 300.0 gaveUp camera gone aborted=true",
  "resumed: type Resumed",
  "resumed: notifies sequenceResumed info",
  "resumed: title Sequence resumed",
  "resumed: detail ",
  "resumed: critical false",
  "resumed: recovery none",
  "paused: type Paused",
  "paused: notifies sequencePaused info",
  "paused: title Sequence paused",
  "paused: detail Paused by request",
  "paused: critical false",
  "paused: recovery none",
  "photometry frame: type PhotometryFrame",
  "photometry frame: notifies null null",
  "photometry frame: title Photometry frame",
  "photometry frame: detail SN 2026abc frame 4/30 V \u00b7 SNR 80.0 \u00b7 FWHM 2.50\" \u00b7 PASS",
  "photometry frame: critical false",
  "photometry frame: recovery none",
  "photometry cadence: type PhotometryCadenceBroken",
  "photometry cadence: notifies null null",
  "photometry cadence: title Cadence broken",
  "photometry cadence: detail frame 5/30: 200.0s gap (max 120.0s); break #1",
  "photometry cadence: critical false",
  "photometry cadence: recovery none",
  "photometry summary: type PhotometrySummary",
  "photometry summary: notifies null null",
  "photometry summary: title Photometry complete",
  "photometry summary: detail SN 2026abc V: 30 frames, 1 cadence breaks, last reject: low SNR",
  "photometry summary: critical false",
  "photometry summary: recovery none",
];
