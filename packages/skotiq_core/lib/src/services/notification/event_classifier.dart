// Which notification, if any, a backend event raises: one classifier, called
// only by [NotificationRouter], which feeds every transport (in-app, mobile
// push, the external ones). The per-category push toggle keys off the same
// category, so a routing rule and a push toggle cannot disagree about what an
// event is. The run dashboard's critical alerts read the typed event in their
// own file and take criticality from [NotificationCategory.isCritical].
//
// The classifier switches over the typed event unions without a default arm,
// so a new event variant does not compile until someone decides whether it
// notifies. It is pure and has no side effects.

import 'dart:convert';

import '../../backend/bridge_event_codec.dart';
import '../../backend/bridge_event_union.dart' as typed_union;
import '../../backend/bridge_events.dart' as typed;
import '../../models/backend/event_types.dart';
import '../../errors/error_text.dart';
import '../../models/notification/notification_categories.dart';
import '../../models/sequence/run_stop_classification.dart';
import '../../models/sequencer/recovery_status.dart';
import '../../utils/device_id.dart';
import '../../utils/logging_service.dart';
import 'notification_template.dart';

/// The devices the native side has said it is connecting and has not yet
/// reported connected.
///
/// The native side publishes the same `Error` event for a device that was
/// lost and for a connect that did not succeed; only the events before it
/// tell them apart (`Connecting`, then `Error`, is a failed connect). A
/// device never seen connecting is treated as one that was connected, so a
/// real loss is never taken for a failed connect.
class ConnectingDevices {
  final Set<String> _ids = <String>{};

  /// Record [event], and answer whether it is the `Error` of a connect that
  /// did not succeed (a first connect or a reconnect attempt).
  bool isFailedConnect(SkotiqEvent event) {
    final payload = typedEventFromWire(event)?.payload;
    if (payload is! typed.EventPayload_Equipment) return false;
    switch (payload.field0) {
      case typed.EquipmentEvent_Connecting(:final deviceId):
        if (deviceId.isNotEmpty) _ids.add(deviceId);
      case typed.EquipmentEvent_Connected(:final deviceId) ||
          typed.EquipmentEvent_Disconnected(:final deviceId):
        _ids.remove(deviceId);
      case typed.EquipmentEvent_Error(:final deviceId):
        return _ids.contains(deviceId);
      default:
    }
    return false;
  }
}

/// What the guiding notice says went wrong.
const String kGuideProblemContextKey = 'guide.problem';

/// One notice per lost-guide-star episode, from the guider's own lost and
/// guiding states rather than from each lost frame.
///
/// The guider reports a lost star on every frame it cannot find it and, while
/// it hunts through clouds, picks a star and loses it again every few
/// seconds. The star counts as lost once it has stayed lost for [lostAfter];
/// that raises one guiding-lost notice. It counts as back once the guider has
/// guided for [recoveredAfter] with no loss, which raises one guiding-recovered
/// notice; until then further losses raise nothing. Guiding stopped on
/// purpose (autofocus, a flip, the operator) ends the episode quietly.
class GuideStarEpisodes {
  GuideStarEpisodes({
    this.lostAfter = const Duration(seconds: 15),
    this.recoveredAfter = const Duration(seconds: 30),
  });

  final Duration lostAfter;
  final Duration recoveredAfter;

  _GuideStarPhase _phase = _GuideStarPhase.guiding;

  /// When the current phase began.
  int _since = 0;

  /// When the guider began guiding without a loss, while lost; null while
  /// the star is lost.
  int? _guidedSince;

  /// Follow [event]; the notice it completes, if any.
  ClassifiedNotification? observe(SkotiqEvent event) {
    final payload = typedEventFromWire(event)?.payload;
    if (payload is! typed.EventPayload_Guiding) return null;
    final at = event.timestamp;
    switch (payload.field0) {
      case typed.GuidingEvent_LostStar():
        _guidedSince = null;
        if (_phase == _GuideStarPhase.guiding) {
          _enter(_GuideStarPhase.losing, at);
        }
      case typed.GuidingEvent_Correction() ||
          typed.GuidingEvent_GuidingStarted():
        if (_phase == _GuideStarPhase.guiding) return null;
        final guidedSince = _guidedSince ??= at;
        if (at - guidedSince < recoveredAfter.inMilliseconds) return null;
        final told = _phase == _GuideStarPhase.lost;
        _enter(_GuideStarPhase.guiding, at);
        // A loss too short to tell ends without a word.
        if (!told) return null;
        return const ClassifiedNotification(
          category: NotificationCategory.guidingRecovered,
          context: <String, String>{},
          severity: EventSeverity.info,
        );
      case typed.GuidingEvent_GuidingStopped() ||
          typed.GuidingEvent_Disconnected() ||
          typed.GuidingEvent_Paused() ||
          typed.GuidingEvent_Looping() ||
          typed.GuidingEvent_Calibrating():
        _enter(_GuideStarPhase.guiding, at);
        return null;
      default:
    }
    if (_phase == _GuideStarPhase.losing &&
        _guidedSince == null &&
        at - _since >= lostAfter.inMilliseconds) {
      _enter(_GuideStarPhase.lost, at);
      return const ClassifiedNotification(
        category: NotificationCategory.guidingLost,
        context: {
          kGuideProblemContextKey:
              'The guide star is lost. The guider keeps looking for it and '
              'the run carries on.',
        },
        severity: EventSeverity.error,
      );
    }
    return null;
  }

  void _enter(_GuideStarPhase phase, int at) {
    _phase = phase;
    _since = at;
    _guidedSince = null;
  }
}

enum _GuideStarPhase {
  guiding,

  /// Lost, not told yet: told once it has been lost for
  /// [GuideStarEpisodes.lostAfter] with no guided stretch long enough to count
  /// as found.
  losing,

  /// Lost, and told; found once guided for [GuideStarEpisodes.recoveredAfter].
  lost,
}

/// What a step problem's notice names as its source: the event carries the
/// problem as one sentence and no step name.
const String kStepProblemSource = 'Sequence';

/// The result of classifying a single backend event: the semantic
/// [NotificationCategory], the context key/value pairs the templates need,
/// and the event's [EventSeverity] (carried through unchanged, except for a
/// decision row that stands for a warning; see [classify]).
class ClassifiedNotification {
  final NotificationCategory category;

  /// Extra, classifier-derived context values (e.g. `target.name`). These
  /// win over the raw scalar fields the router folds in from `event.data`.
  final Map<String, String> context;

  /// The severity of the originating event, carried through verbatim so
  /// the router's min-severity gate and the push priority both see the
  /// same value the backend assigned.
  final EventSeverity severity;

  const ClassifiedNotification({
    required this.category,
    required this.context,
    required this.severity,
  });
}

/// Maps a core [SkotiqEvent] to its [NotificationCategory] (+ context),
/// or `null` when the event is not one the cross-platform notification
/// system surfaces (those events are consumed by dedicated UI surfaces).
class NotificationEventClassifier {
  const NotificationEventClassifier._();

  /// The stop-authorship decision [event] carries, or `null` when it carries
  /// none. The executor's decision rows raise no notification of their own —
  /// they are the only thing on the wire that says WHOSE stop this was, which
  /// is what the router needs before it may tell the phone anything about it.
  static SequenceStopDecision? stopDecisionOf(SkotiqEvent event) {
    final payload = typedEventFromWire(event)?.payload;
    if (payload is! typed.EventPayload_Sequencer) return null;
    final decision = payload.field0;
    if (decision is! typed.SequencerEvent_DecisionLogged) return null;
    return sequenceStopDecisionOf(decision.stop);
  }

  /// Classify [event]. Returns `null` for events that do not map to a
  /// routed category: the ones other surfaces show, and the job, session and
  /// catalog envelopes, which have no typed form.
  static ClassifiedNotification? classify(SkotiqEvent event) {
    final payload = typedEventFromWire(event)?.payload;
    if (payload == null) return null;
    final mapped = _categoryAndContext(payload, event.severity);
    if (mapped == null) return null;
    // Decision rows are published at info whatever they record. The
    // reject-streak and problem-noticed rows stand for a warning, so they are
    // routed at their category's own level and clear its warning floor.
    // A guider that dropped its connection is published as a warning, as is
    // every guiding problem; the guiding-lost notice clears its own floor.
    final severity =
        mapped.$1 == NotificationCategory.problemNoticed ||
            mapped.$1 == NotificationCategory.suggestion ||
            mapped.$1 == NotificationCategory.guidingLost ||
            (_isDecisionRow(payload) &&
                mapped.$1 == NotificationCategory.frameRejected)
        ? mapped.$1.defaultSeverity
        : event.severity;
    return ClassifiedNotification(
      category: mapped.$1,
      context: mapped.$2,
      severity: severity,
    );
  }

  /// The category [event] is told under by its kind and severity, without
  /// the classifier's per-event state, or null when no category tells it.
  static NotificationCategory? categoryOf(typed_union.SkotiqEvent event) =>
      _categoryAndContext(
        event.payload,
        EventSeverity.values.byName(event.severity.name),
      )?.$1;

  static bool _isDecisionRow(typed.EventPayload payload) =>
      payload is typed.EventPayload_Sequencer &&
      payload.field0 is typed.SequencerEvent_DecisionLogged;

  static const Map<String, String> _none = <String, String>{};

  static Map<String, String> _recoveryExitValues(RecoveryExit exit) => {
    'recovery.title': exit.title,
    'recovery.summary': exit.summary,
  };

  static (NotificationCategory, Map<String, String>)? _categoryAndContext(
    typed.EventPayload payload,
    EventSeverity severity,
  ) => switch (payload) {
    typed.EventPayload_Sequencer(:final field0) => _classifySequencer(field0),
    typed.EventPayload_Imaging(:final field0) => _classifyImaging(field0),
    typed.EventPayload_Guiding(:final field0) => _classifyGuiding(
      field0,
      severity,
    ),
    typed.EventPayload_Safety(:final field0) => _classifySafety(field0),
    typed.EventPayload_Equipment(:final field0) => _classifyEquipment(
      field0,
      severity,
    ),
    typed.EventPayload_System(:final field0) => _classifySystem(field0),
    // Shown by their own surfaces (the polar alignment screen, the Smart
    // Exposure goal card).
    typed.EventPayload_PolarAlignment() ||
    typed.EventPayload_PolarAlignmentStatus() ||
    typed.EventPayload_PolarAlignmentImage() ||
    typed.EventPayload_DepthLock() => null,
  };

  /// Context for a failure notification: why the run failed, as a sentence.
  static Map<String, String> _failureContext(String reason) {
    if (isUnexplainedRunFailure(reason)) {
      return const {kFailureReasonContextKey: kUnexplainedFailureReason};
    }
    final text = userFacingError(reason.trim());
    return {
      kFailureReasonContextKey: RegExp(r'[.!?]$').hasMatch(text)
          ? text
          : '$text.',
    };
  }

  /// Context for a stop notification: the run it ended, when the event
  /// carries it. Run identity is what keeps two runs' stops from folding into
  /// one episode (and one run's stop from splitting into two) in
  /// [StopPushArbiter], however long the safing teardown stretched them.
  static Map<String, String> _stopContext(int? runId) =>
      runId == null ? <String, String>{} : {kStopRunIdContextKey: '$runId'};

  static (NotificationCategory, Map<String, String>)? _classifySequencer(
    typed.SequencerEvent event,
  ) {
    switch (event) {
      case typed.SequencerEvent_Started():
        return (NotificationCategory.sequenceStarted, _none);
      case typed.SequencerEvent_Completed():
        return (NotificationCategory.sequenceCompleted, _none);
      case typed.SequencerEvent_Stopped(:final sequenceRunId):
        return (
          NotificationCategory.sequenceStopped,
          _stopContext(sequenceRunId),
        );
      case typed.SequencerEvent_Error(:final message, :final kind):
        // A stopped run's cancellation; `Stopped` follows separately.
        if (kind == typed.SequencerErrorKind.canceled) {
          Log.debug(
            '[$kStopClassificationLogTag] event_classifier: sequencer Error '
            'carrying the cancellation notice -> sequenceStopped',
            source: 'NotificationEventClassifier',
          );
          return (NotificationCategory.sequenceStopped, _stopContext(null));
        }
        // The host says what the error means for the run. Only a problem the
        // run carried on through is a notice of its own: a note belongs to
        // the run's warnings, a pause is told by `Paused`, and a failed step
        // is told by the run's end below, once, if the run does end.
        if (kind != typed.SequencerErrorKind.stepProblem) return null;
        return (
          NotificationCategory.problemNoticed,
          <String, String>{
            'problem.source': kStepProblemSource,
            'problem.message': message,
          },
        );
      // The run's end, and the only event that says a run failed. Its reason
      // is the first fault the run did not survive.
      case typed.SequencerEvent_Failed(:final error):
        return (NotificationCategory.sequenceFailed, _failureContext(error));
      // A happening the run carried on through, told once from its decision
      // row; the run never stops for these. Stop-authorship decisions are
      // consumed by [stopDecisionOf], not classified here.
      case typed.SequencerEvent_DecisionLogged(:final notice):
        return switch (notice) {
          // An autofocus that did not converge: the run continues on the
          // restored focus and the phone gets an INFO, not an alarm.
          typed.SequencerNotice_AutofocusContinued() => (
            NotificationCategory.autofocusContinued,
            _none,
          ),
          // A run imaging unguided is guided again: a recovery, told as
          // good news.
          typed.SequencerNotice_GuidingResumed() => (
            NotificationCategory.guidingRecovered,
            _none,
          ),
          // A streak of rejected frames reached the operator's limit; told
          // once per streak.
          typed.SequencerNotice_RejectStreak(
            :final consecutiveRejects,
            :final reason,
          ) =>
            (
              NotificationCategory.frameRejected,
              <String, String>{
                'frame.streak': consecutiveRejects > 0
                    ? '$consecutiveRejects'
                    : '',
                'frame.reason': reason,
              },
            ),
          // A quality problem the operator has not asked to stop the run for.
          typed.SequencerNotice_ProblemNoticed(:final source, :final problem) =>
            (
              NotificationCategory.problemNoticed,
              <String, String>{
                'problem.source': source,
                'problem.message': problem,
              },
            ),
          // Something to try; nothing is wrong enough to call a problem.
          typed.SequencerNotice_Suggestion(:final source, :final suggestion) =>
            (
              NotificationCategory.suggestion,
              <String, String>{
                'suggestion.source': source,
                'suggestion.message': suggestion,
              },
            ),
          null => null,
        };
      case typed.SequencerEvent_Paused():
        return (NotificationCategory.sequencePaused, _none);
      case typed.SequencerEvent_Resumed():
        return (NotificationCategory.sequenceResumed, _none);
      // The pause it holds is told by Paused.
      case typed.SequencerEvent_ActionHold():
        return null;
      // Shown on the run's surfaces; how the run ended is its terminal event.
      case typed.SequencerEvent_RunEnding():
        return null;
      case typed.SequencerEvent_TargetCompleted(:final targetName):
        return (
          NotificationCategory.targetCompleted,
          <String, String>{'target.name': targetName, 'target.id': ''},
        );
      // The flip's verdict, once per flip. A failed or aborted flip is told
      // by the run's fault banner and, if the run ends, by its failure.
      case typed.SequencerEvent_MeridianFlipOutcome(
        :final outcome,
        :final targetName,
        :final attempts,
      ):
        if (outcome != typed.FlipOutcome.success) return null;
        return (
          NotificationCategory.meridianFlipPerformed,
          <String, String>{
            'flip.target': targetName,
            'flip.attempts': attempts > 1 ? ' after $attempts attempts' : '',
          },
        );
      case typed.SequencerEvent_TriggerFired(:final action, :final triggerName):
        // A trigger whose action is to carry on (a filter change in a rotating
        // Smart Exposure fires one every frame) changed nothing; notifying it
        // buried the real alerts on a linked client.
        if (action == typed.SequencerTriggerAction.continue_) return null;
        return (
          NotificationCategory.triggerFired,
          <String, String>{'trigger.name': triggerName},
        );
      case typed.SequencerEvent_TargetChanged(:final targetName):
        return (
          NotificationCategory.targetStarted,
          <String, String>{'target.name': targetName},
        );
      case typed.SequencerEvent_Recovery(:final stage, :final snapshot):
        return switch (stage) {
          typed.RecoveryStage_Started() => (
            NotificationCategory.recoveryStarted,
            _none,
          ),
          // Shown by the recovery banner.
          typed.RecoveryStage_Progress() => null,
          // Also sent when recovery hands the mount to a meridian flip, which
          // is not a recovery.
          typed.RecoveryStage_Completed() =>
            snapshot.phase == 'Recovered'
                ? (NotificationCategory.recoveryRecovered, _none)
                : null,
          typed.RecoveryStage_GaveUp(:final abortedByUser) => (
            NotificationCategory.recoveryGaveUp,
            _recoveryExitValues(
              RecoveryExit(
                cause: RecoveryCause.fromKind(
                  snapshot.causeKind,
                  snapshot.causeCustomLabel,
                ),
                attempts: snapshot.attemptCount,
                recovered: false,
                abortedByUser: abortedByUser,
              ),
            ),
          ),
        };
      // One rejected frame is not news: the run dashboard and the reject
      // folder carry every one. The operator hears about a streak, once, from
      // the reject-streak decision row above.
      case typed.SequencerEvent_FrameRejected():
      // Shown by the run's own surfaces (progress, plan, scheduler, science).
      case typed.SequencerEvent_NodeStarted() ||
          typed.SequencerEvent_NodeCompleted() ||
          typed.SequencerEvent_Progress() ||
          typed.SequencerEvent_ExposureStarted() ||
          typed.SequencerEvent_ExposureCompleted() ||
          typed.SequencerEvent_InstructionProgress() ||
          typed.SequencerEvent_DitherPerformed() ||
          typed.SequencerEvent_FrameWatchReport() ||
          typed.SequencerEvent_DepthGoalCompleted() ||
          typed.SequencerEvent_FrameAccepted() ||
          typed.SequencerEvent_SchedulerDecision() ||
          typed.SequencerEvent_IntegrationBudget() ||
          typed.SequencerEvent_ExposureAdjusted() ||
          typed.SequencerEvent_PhotometryFrame() ||
          typed.SequencerEvent_PhotometryCadenceBroken() ||
          typed.SequencerEvent_PhotometrySummary() ||
          typed.SequencerEvent_PluginNodeRequested() ||
          typed.SequencerEvent_PluginNodeProgress():
        return null;
    }
  }

  static (NotificationCategory, Map<String, String>)? _classifyImaging(
    typed.ImagingEvent event,
  ) => switch (event) {
    typed.ImagingEvent_ExposureCompleted() => (
      NotificationCategory.frameCaptured,
      <String, String>{'frame': '', 'exposure.duration': ''},
    ),
    typed.ImagingEvent_ExposureCompletedWithFrame(:final frameNumber) => (
      NotificationCategory.frameCaptured,
      <String, String>{'frame': '$frameNumber', 'exposure.duration': ''},
    ),
    typed.ImagingEvent_ExposureFailed(:final error) => (
      NotificationCategory.exposureFailed,
      <String, String>{'frame.reason': error},
    ),
    typed.ImagingEvent_ExposureFailedOld(:final reason) => (
      NotificationCategory.exposureFailed,
      <String, String>{'frame.reason': reason},
    ),
    typed.ImagingEvent_ExposureStarted() ||
    typed.ImagingEvent_ExposureStartedWithFrame() ||
    typed.ImagingEvent_ExposureProgress() ||
    typed.ImagingEvent_ExposureCanceled() ||
    typed.ImagingEvent_DownloadStarted() ||
    typed.ImagingEvent_DownloadCompleted() ||
    typed.ImagingEvent_ImageReady() ||
    typed.ImagingEvent_ImageSaved() ||
    typed.ImagingEvent_TemperatureChanged() ||
    typed.ImagingEvent_ExposureComplete() ||
    typed.ImagingEvent_IntegrationProgress() ||
    typed.ImagingEvent_IntegrationTelemetry() => null,
  };

  static (NotificationCategory, Map<String, String>)? _classifyGuiding(
    typed.GuidingEvent event,
    EventSeverity severity,
  ) => switch (event) {
    // Published at info when the operator disconnected the guider.
    typed.GuidingEvent_Disconnected() =>
      severity.index < EventSeverity.warning.index
          ? null
          : (
              NotificationCategory.guidingLost,
              const {kGuideProblemContextKey: 'The guider disconnected.'},
            ),
    // A lost star is told once per episode by [GuideStarEpisodes], not per
    // frame.
    typed.GuidingEvent_LostStar() ||
    typed.GuidingEvent_Connected() ||
    typed.GuidingEvent_GuidingStarted() ||
    typed.GuidingEvent_GuidingStopped() ||
    typed.GuidingEvent_Paused() ||
    typed.GuidingEvent_Resumed() ||
    typed.GuidingEvent_Settled() ||
    typed.GuidingEvent_SettleTimedOut() ||
    typed.GuidingEvent_StopReason() ||
    typed.GuidingEvent_DitherStarted() ||
    typed.GuidingEvent_DitherCompleted() ||
    typed.GuidingEvent_Correction() ||
    typed.GuidingEvent_Looping() ||
    typed.GuidingEvent_Settling() ||
    typed.GuidingEvent_Calibrating() ||
    typed.GuidingEvent_CalibrationComplete() ||
    typed.GuidingEvent_StarSelected() ||
    typed.GuidingEvent_AppState() ||
    typed.GuidingEvent_GuideStats() => null,
  };

  static (NotificationCategory, Map<String, String>)? _classifySafety(
    typed.SafetyEvent event,
  ) => switch (event) {
    typed.SafetyEvent_MountMotionFault(:final deviceId, :final message) ||
    typed.SafetyEvent_MountPositionUnknown(:final deviceId, :final message) => (
      NotificationCategory.mountFault,
      <String, String>{'mount.device': deviceId, 'mount.message': message},
    ),
    // The operator did this; nothing to tell them.
    typed.SafetyEvent_MountGuardCleared() => null,
    typed.SafetyEvent_WeatherSafe() => (
      NotificationCategory.weatherSafeAgain,
      _none,
    ),
    typed.SafetyEvent_WeatherUnsafe(:final reason) ||
    typed.SafetyEvent_EmergencyStop(:final reason) ||
    typed.SafetyEvent_ParkInitiated(:final reason) => (
      NotificationCategory.weatherUnsafe,
      <String, String>{'weather.reason': reason},
    ),
    typed.SafetyEvent_ParkCompleted() => (
      NotificationCategory.weatherUnsafe,
      const {'weather.reason': 'The mount parked for safety'},
    ),
  };

  /// A device lost or failing. The native side publishes the operator's own
  /// disconnect at info and a notice about a device that is still connected
  /// (no pixel size reported, a setting not restored after a reconnect) as a
  /// warning-level `Error`; neither is a lost device, and the equipment
  /// screens and toasts show them.
  static (NotificationCategory, Map<String, String>)? _classifyEquipment(
    typed.EquipmentEvent event,
    EventSeverity severity,
  ) {
    if (event case typed.EquipmentEvent_PropertyChanged(
      property: 'AutofocusFinished',
      :final value,
    )) {
      return _autofocusOutcome(value);
    }
    if (severity.index < EventSeverity.error.index) return null;
    final (deviceType, deviceId, said) = switch (event) {
      typed.EquipmentEvent_Disconnected(:final deviceType, :final deviceId) => (
        deviceType,
        deviceId,
        null,
      ),
      typed.EquipmentEvent_Error(
        :final deviceType,
        :final deviceId,
        :final message,
      ) =>
        (deviceType, deviceId, message.trim()),
      _ => (null, null, null),
    };
    if (deviceType == null || deviceId == null) return null;
    // The operator-facing template renders this, never the raw id.
    // `friendlyNameFromDeviceId` is the same resolver the run dashboard's
    // feed uses, so a disconnect toast and the event feed cannot name one
    // device two ways.
    final name = _disconnectedDeviceName(deviceId, deviceType);
    return (
      NotificationCategory.equipmentDisconnected,
      <String, String>{
        'equipment.device_type': deviceType,
        'equipment.device_id': deviceId,
        'equipment.device_name': name,
        'equipment.summary': said == null || said.isEmpty
            ? '$name disconnected.'
            : '$name: $said',
      },
    );
  }

  /// An autofocus sweep's outcome, the one every sweep publishes. A sweep a
  /// run ran that missed focus is told by the run's continuation notice
  /// instead, so it is not told twice.
  static (NotificationCategory, Map<String, String>)? _autofocusOutcome(
    String value,
  ) {
    final Object? outcome;
    try {
      outcome = jsonDecode(value);
    } on FormatException {
      return null;
    }
    if (outcome is! Map<String, dynamic>) return null;
    final hfr = switch (outcome['result']) {
      {'best_hfr': final num value} when value.isFinite && value > 0 => value,
      _ => null,
    };
    return switch (outcome['status']) {
      'Success' => (
        NotificationCategory.autofocusCompleted,
        <String, String>{
          'autofocus.summary': hfr == null
              ? 'Autofocus run completed.'
              : 'Autofocus run completed (HFR: ${hfr.toStringAsFixed(2)}).',
        },
      ),
      'Failure' when outcome['in_run'] != true => (
        NotificationCategory.autofocusFailed,
        _none,
      ),
      _ => null,
    };
  }

  /// The name a disconnect notification calls the device.
  ///
  /// Falls back down a chain rather than ever emitting an empty fragment:
  /// friendly name -> the device id we could not humanize -> the device type
  /// -> a generic noun. The empty-string case is real: some backend
  /// disconnect events carry no `device_id` at all (see
  /// `UsbDisconnectLog.recordDisconnect`, which synthesizes `<unknown>` for
  /// the same reason).
  static String _disconnectedDeviceName(String deviceId, String deviceType) {
    if (deviceId.isNotEmpty) {
      final friendly = friendlyNameFromDeviceId(deviceId);
      if (friendly.isNotEmpty && friendly != deviceId) return friendly;
      // Unhumanizable id: prefer the type over dumping a wire identifier.
      if (deviceType.isNotEmpty) return deviceType;
      return friendly;
    }
    if (deviceType.isNotEmpty) return deviceType;
    return 'A device';
  }

  static (NotificationCategory, Map<String, String>)? _classifySystem(
    typed.SystemEvent event,
  ) => switch (event) {
    typed.SystemEvent_DiskSpaceLow() => (
      NotificationCategory.diskSpaceLow,
      _none,
    ),
    typed.SystemEvent_Initialized() ||
    typed.SystemEvent_ShuttingDown() ||
    typed.SystemEvent_Error() ||
    typed.SystemEvent_Notification() ||
    typed.SystemEvent_EventsDropped() => null,
  };
}
