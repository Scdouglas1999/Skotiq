// Overview's "Log": the night in one list, newest first.
//
// Three sources, merged by time:
//  * the run feed: device, guider, safety and sequencer events, folded and
//    named the way the Sequencer's trigger feed shows them;
//  * the session's frames from captured_images, which carry the frame
//    number, the filter, the verdict and the HFR the feed's "Frame accepted"
//    row does not;
//  * the autofocus results this app saw finish, with position and HFR.
// The feed's per-frame and telemetry rows are dropped: the frame rows above
// say the same thing with more, and guide corrections or progress ticks
// would push every other line out of the list.
//
// The feed is recorded here as it arrives rather than read from
// `eventHistoryProvider`, which keeps only the last 100 events of every kind.
// While a frame exposes the camera reports its progress five times a second
// and the guider reports every step, so that history turns over in well under
// a minute: read straight from it, a dither or a guiding row vanished from the
// log a few seconds after it happened while the older autofocus and frame
// rows, which come from longer-lived sources, stayed.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_ui/skotiq_ui.dart' show MetricGridTone;

import 'package:skotiq_core/providers.dart'
    show
        cameraStateProvider,
        eventHistoryProvider,
        filterWheelStateProvider,
        focuserStateProvider,
        guiderStateProvider,
        mountStateProvider,
        rotatorStateProvider,
        runtimeHostSessionProvider;
import 'package:skotiq_core/bridge_events.dart' as sk_events;

import '../../../../services/run_dashboard_providers.dart'
    show
        RunDashboardEvent,
        RunDashboardRowKind,
        RunDashboardEventSeverity,
        isUserFacingRunEvent,
        runDashboardFeedRows;
import '../../night_control_contracts.dart';
import '../../../../services/night_session/night_session_events.dart';
import '../../../../services/night_session/night_session_frames.dart';
import '../../night_format.dart';

/// How many feed events the log keeps, oldest dropped first.
const int kNightLogFeedLimit = 400;

/// How many lines the log keeps, oldest dropped first.
const int kNightLogMaxEntries = 200;

/// Feed events the log leaves out: per-frame rows the session rows replace,
/// and telemetry that is not an event of the night.
bool _leftOutOfNightLog(sk_events.SkotiqEvent event) => switch (event.payload) {
      sk_events.EventPayload_Sequencer(
        field0: sk_events.SequencerEvent_FrameAccepted() ||
            sk_events.SequencerEvent_FrameRejected() ||
            sk_events.SequencerEvent_ExposureCompleted() ||
            sk_events.SequencerEvent_Progress() ||
            sk_events.SequencerEvent_InstructionProgress() ||
            // A per-frame "keep the planned length" decision; a real
            // adjustment stays.
            sk_events.SequencerEvent_ExposureAdjusted(unchanged: true)
      ) =>
        true,
      sk_events.EventPayload_Imaging(
        field0: sk_events.ImagingEvent_ExposureCompleted() ||
            sk_events.ImagingEvent_ExposureCompletedWithFrame() ||
            sk_events.ImagingEvent_ExposureComplete() ||
            sk_events.ImagingEvent_ExposureProgress() ||
            sk_events.ImagingEvent_TemperatureChanged()
      ) =>
        true,
      sk_events.EventPayload_Equipment(
        field0: sk_events.EquipmentEvent_CameraTemperatureChanged()
      ) =>
        true,
      sk_events.EventPayload_Guiding(
        field0: sk_events.GuidingEvent_Correction() ||
            sk_events.GuidingEvent_GuideStats() ||
            sk_events.GuidingEvent_AppState()
      ) =>
        true,
      _ => false,
    };

/// The feed events the log keeps, newest first, recorded as they reach
/// `eventHistoryProvider` and held after that history has moved on.
final nightLogFeedEventsProvider =
    NotifierProvider<NightLogFeedRecorder, List<sk_events.SkotiqEvent>>(
  NightLogFeedRecorder.new,
);

class NightLogFeedRecorder extends Notifier<List<sk_events.SkotiqEvent>> {
  @override
  List<sk_events.SkotiqEvent> build() {
    ref.watch(runtimeHostSessionProvider);
    ref.listen<List<sk_events.SkotiqEvent>>(
      eventHistoryProvider,
      (previous, next) => _record(previous ?? const [], next),
    );
    return _kept(ref.read(eventHistoryProvider)).toList(growable: false);
  }

  static Iterable<sk_events.SkotiqEvent> _kept(
    Iterable<sk_events.SkotiqEvent> events,
  ) =>
      events.where(
        (event) => isUserFacingRunEvent(event) && !_leftOutOfNightLog(event),
      );

  /// The history only ever gains events at its front; the ones not in
  /// [previous] are new. By identity: the history holds each event once.
  void _record(
    List<sk_events.SkotiqEvent> previous,
    List<sk_events.SkotiqEvent> next,
  ) {
    final seen = Set<sk_events.SkotiqEvent>.identity()..addAll(previous);
    final fresh = _kept(next.takeWhile((event) => !seen.contains(event)));
    if (fresh.isEmpty) return;
    final merged = <sk_events.SkotiqEvent>[...fresh, ...state];
    state = merged.length > kNightLogFeedLimit
        ? merged.sublist(0, kNightLogFeedLimit)
        : merged;
  }
}

MetricGridTone _toneOf(RunDashboardEventSeverity severity) =>
    switch (severity) {
      RunDashboardEventSeverity.critical ||
      RunDashboardEventSeverity.error =>
        MetricGridTone.bad,
      RunDashboardEventSeverity.warning => MetricGridTone.warning,
      RunDashboardEventSeverity.info => MetricGridTone.neutral,
    };

/// Connected devices' names by device id. Device events carry only the id;
/// the log names the device the way the Equipment card does.
final nightLogDeviceNamesProvider = Provider<Map<String, String>>((ref) {
  final pairs = <(String?, String?)>[
    ref.watch(cameraStateProvider.select((s) => (s.deviceId, s.deviceName))),
    ref.watch(mountStateProvider.select((s) => (s.deviceId, s.deviceName))),
    ref.watch(focuserStateProvider.select((s) => (s.deviceId, s.deviceName))),
    ref.watch(
      filterWheelStateProvider.select((s) => (s.deviceId, s.deviceName)),
    ),
    ref.watch(rotatorStateProvider.select((s) => (s.deviceId, s.deviceName))),
    ref.watch(guiderStateProvider.select((s) => (s.deviceId, s.deviceName))),
  ];
  return {
    for (final (id, name) in pairs)
      if (id != null && id.isNotEmpty && name != null && name.isNotEmpty)
        id: name,
  };
});

String _feedLine(RunDashboardEvent event, Map<String, String> names) {
  var message = event.message;
  for (final entry in names.entries) {
    if (message.endsWith(entry.key)) {
      message =
          message.substring(0, message.length - entry.key.length) + entry.value;
      break;
    }
  }
  final base = message.isEmpty ? event.title : '${event.title} · $message';
  return event.repeatCount > 1 ? '$base ×${event.repeatCount}' : base;
}

final nightLogProvider = Provider<List<NightLogEntryVm>>((ref) {
  final feed = runDashboardFeedRows(ref.watch(nightLogFeedEventsProvider));
  final lights = ref.watch(nightSessionLightRowsProvider);
  final autofocus = ref.watch(
    nightSessionEventsProvider.select((events) => events.autofocusRuns),
  );

  final names = ref.watch(nightLogDeviceNamesProvider);
  // The guider's stop and its reason arrive as two events: "Guiding stopped"
  // above "Guiding stopped because the run was stopped" said it twice.
  final reasonedStops = <DateTime>[
    for (final event in feed)
      if (event.kind == RunDashboardRowKind.guidingStopReason) event.time,
  ];
  bool saidWithReason(RunDashboardEvent event) =>
      event.kind == RunDashboardRowKind.guidingStopped &&
      reasonedStops.any(
        (at) => at.difference(event.time).abs() <= const Duration(seconds: 5),
      );
  final entries = <NightLogEntryVm>[
    for (final event in feed)
      if (!saidWithReason(event))
        NightLogEntryVm(
          at: event.time,
          message: NightText.literal(_feedLine(event, names)),
          tone: _toneOf(event.severity),
        ),
  ];

  final firstFrame = lights.length > kNightLogMaxEntries
      ? lights.length - kNightLogMaxEntries
      : 0;
  for (var i = firstFrame; i < lights.length; i++) {
    final row = lights[i];
    final filter = row.filter;
    final hfr = row.hfr;
    final rejected = !row.isAccepted;
    final reason = row.rejectionReason;
    entries.add(
      NightLogEntryVm(
        at: row.capturedAt,
        message: NightText(
          rejected ? 'nightSessionLogFrameRejected' : 'nightSessionLogFrame',
          params: <String, String>{
            'n': '${i + 1}',
            'filter': filter == null || filter.isEmpty ? '' : ' $filter',
            'hfr': hfr == null ? '' : nightHfrClause(hfr),
            'reason': rejected && reason != null && reason.isNotEmpty
                ? ' ($reason)'
                : '',
          },
        ),
        tone: rejected ? MetricGridTone.bad : MetricGridTone.neutral,
      ),
    );
  }

  for (final run in autofocus) {
    final position = run.position;
    final hfr = run.hfr;
    final duration = nightDuration(run.duration?.inSeconds.toDouble());
    entries.add(
      NightLogEntryVm(
        at: run.at,
        message: position == null
            ? const NightText('nightSessionLogAutofocusDone')
            : NightText(
                'nightSessionLogAutofocus',
                params: <String, String>{
                  'position': nightGrouped(position),
                  'hfr': hfr == null ? '' : nightHfrClause(hfr),
                  'duration': duration == null ? '' : ' · $duration',
                },
              ),
      ),
    );
  }

  // Newest first; past the cap the oldest lines go.
  entries.sort((a, b) => b.at.compareTo(a.at));
  return entries.length > kNightLogMaxEntries
      ? entries.sublist(0, kNightLogMaxEntries)
      : entries;
});
