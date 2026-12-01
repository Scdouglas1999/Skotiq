import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
// The typed bridge event union (`SkotiqEvent` / `EventCategory` /
// `EventSeverity`) collides by name with the wire/JSON event model that the
// unprefixed barrel above keeps canonical, so the typed surface is imported
// from the core's dedicated typed-event seam under the `sk_events` prefix.
// (The non-colliding members — `EventPayload_*` variants, the display helpers,
// `isCriticalEvent` — are reachable unprefixed off the barrel, but we keep them
// behind the prefix here so every typed-event reference in this file reads from
// one place.)
import 'package:skotiq_core/bridge_events.dart' as sk_events;
import 'package:skotiq_astro/skotiq_astro.dart';

/// The active target during execution.
///
/// Prefers the live `currentTarget` name from `sequenceProgressProvider`
/// (set by the executor) and falls back to the first `TargetHeaderNode`
/// in the loaded sequence. Returns null when nothing is loaded — the
/// dashboard shows an idle state in that case.
final runDashboardActiveTargetProvider = Provider<TargetHeaderNode?>((ref) {
  final sequence = ref.watch(currentSequenceProvider);
  if (sequence == null) return null;

  final progress = ref.watch(sequenceProgressProvider);
  final liveName = progress.currentTarget;

  if (liveName != null && liveName.isNotEmpty) {
    for (final t in sequence.targetHeaders) {
      if (t.targetName == liveName) return t;
    }
  }

  if (sequence.targetHeaders.isNotEmpty) {
    return sequence.targetHeaders.first;
  }
  return null;
});

/// Sky-derived stats for the active target evaluated against the observer
/// location stored in app settings. Returns null when location isn't set or
/// no target is active.
class RunDashboardSkyStats {
  final double altitudeDeg;

  /// Azimuth in degrees (0 = north, 90 = east).
  final double azimuthDeg;

  /// Time remaining until the target falls below the user-configured
  /// effective horizon. `null` when the target is circumpolar with
  /// respect to that horizon, [Duration.zero] when it's already below.
  final Duration? timeToSet;

  /// Time remaining until meridian transit, or null if already past.
  final Duration? timeToTransit;

  /// The horizon (in degrees) that [timeToSet] was computed against —
  /// kept here so the UI can label the stat correctly when the user
  /// changes the effective horizon between non-zero (e.g. 20°) values.
  final double horizonDeg;

  const RunDashboardSkyStats({
    required this.altitudeDeg,
    required this.azimuthDeg,
    required this.timeToSet,
    required this.timeToTransit,
    required this.horizonDeg,
  });
}

final runDashboardSkyStatsProvider = Provider<RunDashboardSkyStats?>((ref) {
  final target = ref.watch(runDashboardActiveTargetProvider);
  if (target == null) return null;

  final location = ref.watch(appObserverLocationProvider);
  if (location == null) return null;

  // Single shared 30s tick across the whole dashboard. Sky altitude only
  // moves at ~0.25°/min so a 30s cadence is plenty for the dashboard
  // header and avoids waking the executor.
  final tickAsync = ref.watch(tickerProvider(TickerCadence.thirtySeconds));
  final now = tickAsync.valueOrNull ?? DateTime.now();
  final (altitude, azimuth) = AstronomyCalculations.objectAltAz(
    raDeg: target.raHours * 15.0,
    decDeg: target.decDegrees,
    dt: now,
    latitudeDeg: location.latitude,
    longitudeDeg: location.longitude,
  );

  final transit = AstronomyCalculations.transitOnUtcDate(
    raDeg: target.raHours * 15.0,
    decDeg: target.decDegrees,
    date: now.toUtc(),
    longitudeDeg: location.longitude,
  );
  Duration? timeToTransit;
  if (transit.isAfter(now)) {
    timeToTransit = transit.difference(now);
  }

  // The site's altitude floor, the one every time-to-set reads.
  final floor = ref.watch(altitudeFloorProvider);
  final horizonDeg = floor.atAzimuth(azimuth);
  final timeToSet = floor.timeUntilBelow(
    raDeg: target.raHours * 15.0,
    decDeg: target.decDegrees,
    now: now,
    latitudeDeg: location.latitude,
    longitudeDeg: location.longitude,
  );

  return RunDashboardSkyStats(
    altitudeDeg: altitude,
    azimuthDeg: azimuth,
    timeToSet: timeToSet,
    timeToTransit: timeToTransit,
    horizonDeg: horizonDeg,
  );
});

enum RunDashboardEventSeverity { info, warning, error, critical }

/// What a feed row stands for, as the feed's folds read it: one stop of a
/// run, one run's completion, a cooler set-point, the guider stopping, the
/// guider's reason for a stop, or any other event.
enum RunDashboardRowKind {
  stop,
  completion,
  coolerSetpoint,
  guidingStopped,
  guidingStopReason,
  other,
}

/// A normalised event entry for the trigger feed.
class RunDashboardEvent {
  /// Stable identity for de-duplication / banner dismissal. Sourced from
  /// the bridge's monotonic `eventId`.
  final BigInt eventId;
  final DateTime time;
  final RunDashboardEventSeverity severity;
  final String category;
  final String title;
  final String message;

  /// True for events that the user must not miss — drives the persistent
  /// banner at the top of the dashboard.
  final bool isCritical;

  /// How many consecutive identical events this row stands for.
  ///
  /// 1 for a lone event. The feed only holds a handful of rows, so a condition
  /// that re-reports itself would otherwise evict everything else.
  final int repeatCount;

  /// What this critical event is about when a newer event about the same
  /// thing supersedes it: a second meridian flip failure replaces the first
  /// in the banner rather than queueing behind it. Null for events that stand
  /// on their own.
  final String? faultKey;

  /// True for a fault of the run itself (a flip failure, a sequencer error,
  /// a failed run). The banner drops it once the run goes on: resumed after
  /// the pause it caused, or a new run started.
  final bool isRunFault;

  final RunDashboardRowKind kind;

  const RunDashboardEvent({
    required this.eventId,
    required this.time,
    required this.severity,
    required this.category,
    required this.title,
    required this.message,
    required this.isCritical,
    this.repeatCount = 1,
    this.faultKey,
    this.isRunFault = false,
    this.kind = RunDashboardRowKind.other,
  });

  RunDashboardEvent withRepeatCount(int count) => RunDashboardEvent(
        eventId: eventId,
        time: time,
        severity: severity,
        category: category,
        title: title,
        message: message,
        isCritical: isCritical,
        repeatCount: count,
        faultKey: faultKey,
        isRunFault: isRunFault,
        kind: kind,
      );

  /// Same event, same words: what the banner treats as one entry. The id
  /// alone is not enough on a linked client, where it is the host's
  /// millisecond timestamp and two events of one millisecond share it.
  bool sameAs(RunDashboardEvent other) =>
      other.eventId == eventId &&
      other.title == title &&
      other.message == message &&
      other.category == category;
}

/// Identical rows further apart than this are separate happenings, not a
/// repeat: two stops of two different runs read the same but were two
/// operator decisions twenty minutes apart, and folding them rewrites the
/// night. Live repeat storms (a flapping condition) land within seconds.
const _collapseWindow = Duration(minutes: 10);

/// Collapse runs of identical adjacent events into one row carrying a count.
///
/// Identity is the rendered content (category/title/message/severity), not
/// `eventId`: these are genuinely distinct events that happen to say the same
/// thing, which is exactly the case a reader gains nothing from seeing
/// repeated. Only ADJACENT events collapse, so an interleaved different event
/// still breaks the run and the ordering stays truthful. The retained row keeps
/// the NEWEST occurrence's identity and timestamp — "when did this last happen"
/// is the useful question.
List<RunDashboardEvent> collapseRepeatedEvents(
  Iterable<RunDashboardEvent> events,
) {
  final out = <RunDashboardEvent>[];
  // The window measures neighbour-to-neighbour, not first-to-latest: a storm
  // re-reporting every minute for half an hour is still ONE condition, and
  // anchoring on the retained (newest) row would split it and evict the rows
  // that name the cause. Rows arrive newest-first, so the chain's previous
  // occurrence is the one processed last.
  DateTime? chainPreviousTime;
  for (final event in events) {
    final last = out.isEmpty ? null : out.last;
    final isRepeat = last != null &&
        // A stop row is one press or one abort by construction of the fold
        // above; an xN badge would multiply the operator's action.
        event.kind != RunDashboardRowKind.stop &&
        // One completed run reaches the wire twice (the executor's explicit
        // SequenceCompleted AND the state-change arm), so completion rows
        // fold below WITHOUT a badge — "Sequence complete x2" reads as two
        // completions that never happened.
        event.kind != RunDashboardRowKind.completion &&
        last.category == event.category &&
        last.title == event.title &&
        last.message == event.message &&
        last.severity == event.severity &&
        (chainPreviousTime ?? last.time).difference(event.time).abs() <=
            _collapseWindow;
    // A warm-up ramp moves the set-point a third of a degree every ten
    // seconds, about ninety rows that buried everything else in the log.
    // Adjacent set-points fold into the newest, without a count: only the
    // set-point now in force matters.
    final isSetpointStep = last != null &&
        event.kind == RunDashboardRowKind.coolerSetpoint &&
        last.kind == RunDashboardRowKind.coolerSetpoint &&
        (chainPreviousTime ?? last.time).difference(event.time).abs() <=
            _collapseWindow;
    if (isSetpointStep) {
      chainPreviousTime = event.time;
    } else if (isRepeat) {
      out[out.length - 1] = last.withRepeatCount(last.repeatCount + 1);
      chainPreviousTime = event.time;
    } else {
      out.add(event);
      chainPreviousTime = event.time;
    }
  }
  return out;
}

RunDashboardEventSeverity _mapSeverity(sk_events.EventSeverity sev) {
  switch (sev) {
    case sk_events.EventSeverity.info:
      return RunDashboardEventSeverity.info;
    case sk_events.EventSeverity.warning:
      return RunDashboardEventSeverity.warning;
    case sk_events.EventSeverity.error:
      return RunDashboardEventSeverity.error;
    case sk_events.EventSeverity.critical:
      return RunDashboardEventSeverity.critical;
  }
}

String _categoryLabel(sk_events.EventCategory cat) {
  switch (cat) {
    case sk_events.EventCategory.equipment:
      return 'Equipment';
    case sk_events.EventCategory.imaging:
      return 'Imaging';
    case sk_events.EventCategory.guiding:
      return 'Guiding';
    case sk_events.EventCategory.sequencer:
      return 'Sequencer';
    case sk_events.EventCategory.safety:
      return 'Safety';
    case sk_events.EventCategory.system:
      return 'System';
    case sk_events.EventCategory.polarAlignment:
      return 'Polar align';
  }
}

/// Whether [event] itself claims to be at least an error.
///
/// Guards against payload-type classification escalating an event above the
/// severity it declares.
bool _isAtLeastError(sk_events.SkotiqEvent event) =>
    event.severity == sk_events.EventSeverity.error ||
    event.severity == sk_events.EventSeverity.critical;

/// True when this bridge event is a stopped run's cancellation `Error`. It
/// names nobody: every way a run is stopped sends it.
bool _isRunCancellation(sk_events.SkotiqEvent event) =>
    switch (_sequencerEvent(event)) {
      sk_events.SequencerEvent_Error(
        kind: sk_events.SequencerErrorKind.cancelled,
      ) =>
        true,
      _ => false,
    };

/// True when this bridge event is a stopped run's cancellation decision row.
bool _isCancellationRow(sk_events.SkotiqEvent event) =>
    switch (_sequencerEvent(event)) {
      sk_events.SequencerEvent_DecisionLogged(
        stop: sk_events.SequencerStop_Cancelled(),
      ) =>
        true,
      _ => false,
    };

sk_events.SequencerEvent? _sequencerEvent(sk_events.SkotiqEvent event) =>
    switch (event.payload) {
      sk_events.EventPayload_Sequencer(:final field0) => field0,
      _ => null,
    };

/// Whether this event is POSITIVE EVIDENCE that the operator ended the run:
/// ONLY the manual-intervention decision the executor logs from
/// SequencerExecutor::stop ("Operator: stop ..."). The cancel-notice Error
/// and the cancel-notice lifecycle decision are NOT evidence — every
/// cancellation path emits them, including a weather/dome ParkAndAbort with
/// nobody present (the trigger monitor cancels through the same
/// is_cancelled machinery), so claiming "Stopped by request" off them invents
/// an operator action nobody took.
bool _isOperatorStopEvidence(sk_events.SkotiqEvent event) =>
    _stopDecision(event)?.author == SequenceStopAuthor.operatorPress;

/// The stop-authorship decision this bridge event carries, read through the
/// SHARED vocabulary in `run_stop_classification.dart` — the same reader the
/// notification router uses on the core-typed stream, so the feed row and the
/// phone push can never disagree about whose stop it was.
SequenceStopDecision? _stopDecision(sk_events.SkotiqEvent event) =>
    switch (_sequencerEvent(event)) {
      sk_events.SequencerEvent_DecisionLogged(:final stop) =>
        sequenceStopDecisionOf(stop),
      _ => null,
    };

/// The system decision the executor logs when the AUTOPILOT commanded the
/// stop (origin `scheduler` on the stop API). Evidence of a cause — just
/// not a human one.
bool _isAutopilotStopEvidence(sk_events.SkotiqEvent event) =>
    _stopDecision(event)?.author == SequenceStopAuthor.autopilot;

/// The run this stop-family event belongs to, when the wire carries it.
/// Episode identity: two events of DIFFERENT runs may never fold together,
/// and two of the SAME run always may, however far apart the safing
/// teardown stretched them.
int? _stopFamilyRunId(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return null;
  final sequencerEvent = payload.field0;
  if (sequencerEvent is sk_events.SequencerEvent_Stopped) {
    return sequencerEvent.sequenceRunId;
  }
  if (sequencerEvent is sk_events.SequencerEvent_DecisionLogged) {
    return sequencerEvent.sequenceRunId;
  }
  return null;
}

/// The rest of the stop family — cause-neutral members that mark THAT the
/// run ended, not WHY: the terminal `Stopped` pair, the cancel-notice Error,
/// and the cancel-notice lifecycle decision.
bool _isNeutralStopFamilyEvent(sk_events.SkotiqEvent event) =>
    _isRunCancellation(event) ||
    _isCancellationRow(event) ||
    _sequencerEvent(event) is sk_events.SequencerEvent_Stopped;

/// Which once-per-press producer this event is, or null for the neutral
/// `Stopped` pair (one press legitimately publishes two of those). Each of
/// these kinds fires exactly once per operator stop request, which makes
/// repetition of a kind the honest press counter: one press's producers span
/// seconds (the stop API publishes after the safing teardown) while a mashed
/// Stop repeats every couple of seconds — no time window can separate those,
/// but identity can.
String? _stopEvidenceKind(sk_events.SkotiqEvent event) {
  if (_isRunCancellation(event)) return 'error-notice';
  if (_isCancellationRow(event)) return 'decision-notice';
  switch (_stopDecision(event)?.author) {
    case SequenceStopAuthor.operatorPress:
      return 'manual-intervention';
    case SequenceStopAuthor.autopilot:
      return 'autopilot-decision';
    case SequenceStopAuthor.system:
    case null:
      return null;
  }
}

/// How far apart two members of ONE stop episode can plausibly land: the
/// api-published `Stopped` trails the press by the safing teardown
/// (exposure abort + park + dome), which is minutes at the very worst.
const _stopEpisodeSpan = Duration(minutes: 2);

class _StopGroup {
  final int outIndex;
  final Set<String> kinds = <String>{};

  /// The episode's SPINE: the first-seen member plus every member that
  /// carried a run id. Id-less members measure their join distance to the
  /// spine only — never to fellow id-less members — because letting each
  /// id-less join extend the reach turns the bound into a stepping-stone
  /// chain that can absorb (and delete) a stop arbitrarily far away.
  final List<DateTime> spineTimes;
  int? runId;
  _StopGroup(DateTime anchor, this.outIndex) : spineTimes = [anchor];

  Duration nearestSpineDistance(DateTime time) => spineTimes
      .map((t) => t.difference(time).abs())
      .reduce((a, b) => a < b ? a : b);
}

/// Fold each press (or abort) of the stop family into ONE row, regardless of
/// what landed between its producers: park/dome/device rows routinely
/// interleave them, and the api-published `Stopped` can trail the executor's
/// notices by however long the safing teardown takes, so NO time window is
/// used. Identity comes from the stream instead:
///
/// - A run stops at most once, so every family member between two
///   `Started` boundaries belongs to one stop episode; a `Started` closes
///   all open groups (two runs' stops can never merge).
/// - Within the episode, a group accepts at most one member of each
///   once-per-press kind, so a repeated kind — the fingerprint of a second
///   press — starts a new group and mashing Stop stays one row per press.
/// - Members join the NEAREST eligible group by time.
///
/// A group claims "Stopped by request" only when a member is operator
/// evidence (the manual-intervention decision); a safety abort keeps a
/// cause-neutral message. The emitted row keeps its OWN time and eventId —
/// only the message is copied in, so the feed stays newest-first and row
/// identity is stable. Groups never wear an xN badge — that would say it
/// happened N times.
/// One run's completion arrives twice on the wire (explicit terminal +
/// state-change echo). Keep ONE row, badge-free: a x2 would claim two
/// completions, and two rows would too.
List<RunDashboardEvent> _foldDuplicateCompletions(
  List<RunDashboardEvent> rows,
) {
  final out = <RunDashboardEvent>[];
  for (final row in rows) {
    if (row.kind == RunDashboardRowKind.completion &&
        out.isNotEmpty &&
        out.last.kind == RunDashboardRowKind.completion &&
        out.last.time.difference(row.time).abs() <=
            const Duration(seconds: 10)) {
      continue;
    }
    out.add(row);
  }
  return out;
}

List<RunDashboardEvent> _foldStopFamilyRows(
  Iterable<sk_events.SkotiqEvent> events,
) {
  final out = <RunDashboardEvent>[];
  final groups = <_StopGroup>[];
  for (final event in events) {
    final evidence =
        _isOperatorStopEvidence(event) || _isAutopilotStopEvidence(event);
    final family = evidence || _isNeutralStopFamilyEvent(event);
    final row = runDashboardEventOf(event);
    if (!family && row.kind != RunDashboardRowKind.stop) {
      final payload = event.payload;
      if (payload is sk_events.EventPayload_Sequencer &&
          payload.field0 is sk_events.SequencerEvent_Started) {
        // Run boundary: anything older belongs to a previous run's episode.
        groups.clear();
      }
      out.add(row);
      continue;
    }
    final kind = _stopEvidenceKind(event);
    final runId = _stopFamilyRunId(event);
    _StopGroup? group;
    Duration? bestDistance;
    for (final candidate in groups) {
      if (kind != null && candidate.kinds.contains(kind)) continue;
      // Run identity outranks time: same run always joins (the safing
      // teardown can stretch one episode's producers arbitrarily far),
      // different runs never do.
      if (runId != null && candidate.runId != null) {
        if (candidate.runId != runId) continue;
        group = candidate;
        break;
      }
      final distance = candidate.nearestSpineDistance(row.time);
      // For id-less members the Started boundary is the primary separator,
      // but it is published by exactly one producer — anywhere it is
      // missing (an attached session, a truncated stream) an unbounded
      // join would absorb an arbitrarily old stop row and DELETE it from
      // the night's record. Past the bound the fold degrades to two rows,
      // which is the honest direction.
      if (distance > _stopEpisodeSpan) continue;
      if (bestDistance == null || distance < bestDistance) {
        group = candidate;
        bestDistance = distance;
      }
    }
    if (group == null) {
      final started = _StopGroup(row.time, out.length);
      if (kind != null) started.kinds.add(kind);
      started.runId = runId;
      groups.add(started);
      out.add(row);
      continue;
    }
    if (kind != null) group.kinds.add(kind);
    group.runId ??= runId;
    if (runId != null) group.spineTimes.add(row.time);
    // If this member knows the cause and the emitted row does not, the row
    // learns the MESSAGE only — time, eventId, and position stay the
    // emitted row's own.
    final at = group.outIndex;
    if (out[at].message.isEmpty && row.message.isNotEmpty) {
      final kept = out[at];
      out[at] = RunDashboardEvent(
        eventId: kept.eventId,
        time: kept.time,
        severity: kept.severity,
        category: kept.category,
        title: kept.title,
        message: row.message,
        isCritical: kept.isCritical,
        repeatCount: kept.repeatCount,
        kind: kept.kind,
      );
    }
  }
  return out;
}

/// Convert a freezed bridge event into the dashboard's compact model.
///
/// Uses the exhaustive switch helpers in `event_display.dart` so a new
/// payload variant becomes a compile error here instead of a silent
/// "Unknown event" row on the live rig.
RunDashboardEvent runDashboardEventOf(sk_events.SkotiqEvent event) {
  final ms = event.timestamp.toInt();
  // A stop is still worth a row in the feed — it is how the operator
  // reconstructs the night — but it is an INFO row that says what happened,
  // not a critical "Sequencer error".
  if (_isOperatorStopEvidence(event) ||
      _isAutopilotStopEvidence(event) ||
      _isNeutralStopFamilyEvent(event)) {
    return RunDashboardEvent(
      eventId: event.eventId,
      time: DateTime.fromMillisecondsSinceEpoch(ms),
      severity: RunDashboardEventSeverity.info,
      category: _categoryLabel(event.category),
      title: 'Sequence stopped',
      // Only evidence may claim a cause — and it names WHOSE: the
      // operator's decision or the autopilot's. A bare Stopped may be a
      // safety abort with nobody at the keyboard and stays neutral.
      message: _isOperatorStopEvidence(event)
          ? kSequenceStoppedByRequestMessage
          : _isAutopilotStopEvidence(event)
              ? kSequenceStoppedByAutopilotMessage
              : '',
      isCritical: false,
      kind: RunDashboardRowKind.stop,
    );
  }
  final severity = _mapSeverity(event.severity);
  // `isCriticalEvent` classifies by PAYLOAD type, so on its own it will promote
  // a benign event to critical whenever a payload is reused for something
  // routine. An event's declared severity is the authoritative statement about
  // how bad it is, and nothing should silently escalate past it — the alerting
  // path below already refuses to treat an Info event as critical, and the two
  // must not disagree about the same event.
  final isCritical = sk_events.isCriticalEvent(event) && _isAtLeastError(event);
  final stopWords = _guidingStopWords(event);
  return RunDashboardEvent(
    eventId: event.eventId,
    time: DateTime.fromMillisecondsSinceEpoch(ms),
    severity: isCritical ? RunDashboardEventSeverity.critical : severity,
    category: _categoryLabel(event.category),
    // A guiding stop's reason is a whole sentence ("Guiding stopped because
    // the run was stopped"), so it is the row.
    title: stopWords ?? sk_events.skotiqEventDisplayTitle(event),
    message: stopWords != null
        ? ''
        : _nameDepthGoal(
            humanizeDeviceIds(sk_events.skotiqEventDisplayDetail(event), event),
            event,
          ),
    isCritical: isCritical,
    faultKey: _faultKey(event),
    isRunFault: _isRunFault(event),
    kind: _rowKind(event),
  );
}

/// Why guiding stopped, in words: the event carries the wire code
/// (`run_stopped`), and the log printed it as it came.
String? _guidingStopWords(sk_events.SkotiqEvent event) =>
    switch (event.payload) {
      sk_events.EventPayload_Guiding(
        field0: sk_events.GuidingEvent_StopReason(:final reason?)
      ) =>
        GuidingStopReason.fromWire(reason)?.text,
      _ => null,
    };

RunDashboardRowKind _rowKind(sk_events.SkotiqEvent event) =>
    switch (event.payload) {
      sk_events.EventPayload_Sequencer(
        field0: sk_events.SequencerEvent_Completed()
      ) =>
        RunDashboardRowKind.completion,
      sk_events.EventPayload_Equipment(
        field0: sk_events.EquipmentEvent_CameraCoolingStarted()
      ) =>
        RunDashboardRowKind.coolerSetpoint,
      sk_events.EventPayload_Guiding(
        field0: sk_events.GuidingEvent_GuidingStopped()
      ) =>
        RunDashboardRowKind.guidingStopped,
      sk_events.EventPayload_Guiding(
        field0: sk_events.GuidingEvent_StopReason(:final reason?)
      )
          when _saysWhyGuidingStopped(reason) =>
        RunDashboardRowKind.guidingStopReason,
      _ => RunDashboardRowKind.other,
    };

/// Whether a guider stop reason says why guiding stopped (not why it is
/// paused or settling). A reason this build does not know is printed as it
/// came, which says why too.
bool _saysWhyGuidingStopped(String reason) =>
    switch (GuidingStopReason.fromWire(reason)) {
      GuidingStopReason.sequenceStep ||
      GuidingStopReason.runStopped ||
      GuidingStopReason.runFailed ||
      GuidingStopReason.operator ||
      GuidingStopReason.mountFault =>
        true,
      null => reason.isNotEmpty,
      _ => false,
    };

/// The banner key of a meridian flip outcome. One flip is one thing to know
/// about: its newest failure replaces the older one, and a flip that
/// succeeds clears it.
const String meridianFlipFaultKey = 'meridian_flip';

/// The banner key of a recovery. Its newest event replaces the older one,
/// and the recovery's end clears it.
const String recoveryFaultKey = 'recovery';

/// The banner key of a camera's failed exposures. A camera that reopens
/// fails a frame or two and then images on; its newest failure replaces the
/// older ones, and its next good frame clears them.
const String exposureFaultPrefix = 'exposure_failed:';

/// A failure no camera was named on has the bare prefix as its key.
String exposureFaultKeyOf(String? deviceId) =>
    deviceId == null ? exposureFaultPrefix : '$exposureFaultPrefix$deviceId';

String? _faultKey(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is sk_events.EventPayload_Imaging) {
    return switch (payload.field0) {
      sk_events.ImagingEvent_ExposureFailed() ||
      sk_events.ImagingEvent_ExposureFailedOld() =>
        exposureFaultKeyOf(event.deviceId),
      _ => null,
    };
  }
  if (payload is! sk_events.EventPayload_Sequencer) return null;
  return switch (payload.field0) {
    sk_events.SequencerEvent_MeridianFlipOutcome() => meridianFlipFaultKey,
    sk_events.SequencerEvent_Recovery(
      stage: sk_events.RecoveryStage_Started() ||
          sk_events.RecoveryStage_Progress() ||
          sk_events.RecoveryStage_GaveUp(),
    ) =>
      recoveryFaultKey,
    _ => null,
  };
}

/// True for the event that says a recovery ended with the run going on.
bool isRecoveryEndEvent(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  return payload is sk_events.EventPayload_Sequencer &&
      payload.field0 is sk_events.SequencerEvent_Recovery &&
      (payload.field0 as sk_events.SequencerEvent_Recovery).stage
          is sk_events.RecoveryStage_Completed;
}

/// True for an event that says a frame came off the camera: the camera
/// images again, whatever failed before.
bool isGoodFrameEvent(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  return switch (payload) {
    sk_events.EventPayload_Imaging(field0: final v) => switch (v) {
        sk_events.ImagingEvent_ExposureCompleted() ||
        sk_events.ImagingEvent_ExposureCompletedWithFrame() ||
        sk_events.ImagingEvent_ImageSaved() =>
          true,
        sk_events.ImagingEvent_ExposureComplete(success: final ok) => ok,
        _ => false,
      },
    sk_events.EventPayload_Sequencer(field0: final v) =>
      v is sk_events.SequencerEvent_ExposureCompleted,
    _ => false,
  };
}

bool _isRunFault(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return false;
  return switch (payload.field0) {
    sk_events.SequencerEvent_MeridianFlipOutcome() ||
    sk_events.SequencerEvent_Error() ||
    sk_events.SequencerEvent_Failed() =>
      true,
    _ => false,
  };
}

bool isSuccessfulFlipEvent(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return false;
  final sequencerEvent = payload.field0;
  return sequencerEvent is sk_events.SequencerEvent_MeridianFlipOutcome &&
      sequencerEvent.outcome == sk_events.FlipOutcome.success;
}

/// True for the events that say the run goes on: a resume, or a new run.
bool isRunContinuingEvent(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return false;
  return payload.field0 is sk_events.SequencerEvent_Resumed ||
      payload.field0 is sk_events.SequencerEvent_Started;
}

/// Name the goal behind a "depth goal reached" row.
///
/// The shared sentence in `event_display.dart` is about the FILTER, because
/// that is what the operator watched stop early, and every surface renders it
/// identically. The run history is also where they come back days later to
/// find the goal itself — and a goal is addressed by its id and the revision
/// the verdict was reached on — so the identity is appended here rather than
/// pushed into the sentence the other surfaces share.
String _nameDepthGoal(String message, sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return message;
  final sequencer = payload.field0;
  if (sequencer is! sk_events.SequencerEvent_DepthGoalCompleted) {
    return message;
  }
  return '$message · goal ${sequencer.goalId} revision ${sequencer.revision}';
}

/// Swap an internal device id out of a feed row for the name the rest of the
/// app shows.
///
/// The bridge's display helper subtitles every equipment row with
/// `<type> · <device_id>` — live, that reads `Camera · sim_camera_1`, and on
/// the built-in guider `Guider · native:builtin_guider:multi_star`. A device id
/// is a routing key, not something an astrophotographer recognises, and the
/// same feed is what an operator scans to reconstruct their night.
String humanizeDeviceIds(String message, sk_events.SkotiqEvent event) {
  final deviceId = event.deviceId;
  if (deviceId == null || deviceId.isEmpty) return message;
  if (!message.contains(deviceId)) return message;
  final friendly = friendlyNameFromDeviceId(deviceId);
  if (friendly.isEmpty || friendly == deviceId) return message;
  return message.replaceAll(deviceId, friendly);
}

/// Whether [event] is something a user reads their night from.
///
/// The feed is meant to summarise the night; connection and heartbeat
/// plumbing means nothing to an astrophotographer and would evict the events
/// that do. Both still reach the diagnostics log, which is where they belong.
bool isUserFacingRunEvent(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  if (payload is sk_events.EventPayload_Equipment) {
    final equipment = payload.field0;
    // A property change is how a device's state reaches the screens that
    // show it (filter names, a camera setting, autofocus progress); the
    // feed read "Property changed · Filter Wheel · FilterNames".
    return equipment is! sk_events.EquipmentEvent_HeartbeatStarted &&
        equipment is! sk_events.EquipmentEvent_HeartbeatStopped &&
        equipment is! sk_events.EquipmentEvent_PropertyChanged;
  }
  if (payload is sk_events.EventPayload_System) {
    final system = payload.field0;
    return !(system is sk_events.SystemEvent_Notification &&
        system.level.toLowerCase() == 'debug');
  }
  return true;
}

/// [events], newest first, as the trigger feed's rows: user-facing events
/// only, a stop episode folded to one row, a doubled completion to one, and
/// repeats of one condition collapsed with a count.
List<RunDashboardEvent> runDashboardFeedRows(
  Iterable<sk_events.SkotiqEvent> events,
) =>
    collapseRepeatedEvents(
      _foldDuplicateCompletions(
        _foldStopFamilyRows(events.where(isUserFacingRunEvent)),
      ),
    );
