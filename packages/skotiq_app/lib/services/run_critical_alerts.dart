import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/backend.dart' show SkotiqBackend;
import 'package:skotiq_core/bridge_events.dart' as sk_events;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';

import 'run_dashboard_providers.dart';

/// State of critical events that the user has *not* dismissed yet.
///
/// A user who walks away from the laptop for an hour and comes back needs
/// to be able to see at-a-glance whether anything critical happened. The
/// trigger feed alone is not enough — it only holds 5 rows and they
/// scroll off. This notifier holds them until the user dismisses them or
/// clears them all; Tonight's banner (`critical_event_banner.dart`) shows
/// them. [runCriticalAlertsProvider] fills it.
class RunDashboardCriticalEventsNotifier
    extends StateNotifier<List<RunDashboardEvent>> {
  RunDashboardCriticalEventsNotifier(this._ref) : super(const []) {
    // One rig's faults say nothing about another: linking to a different
    // host (or back to this computer) clears them. A phone that moved to a
    // fresh rig kept "Run paused - the mount is parked" from the last one.
    _ref.listen<SkotiqBackend>(backendProvider, (previous, next) {
      if (identical(previous, next)) return;
      scheduleMicrotask(() {
        if (!mounted) return;
        state = const [];
        _ref.read(runDashboardDroppedCriticalCountProvider.notifier).state = 0;
      });
    });
  }

  final Ref _ref;

  /// Maximum number of unsigned events to retain. If the user is
  /// genuinely racking up dozens of unresolved critical events something
  /// is very wrong, but we still want to bound memory.
  static const int _maxRetained = 50;

  void add(RunDashboardEvent event) {
    if (!mounted) return;
    // Skip exact duplicates — the bridge emits the same event to multiple
    // subscribers and we may receive it twice.
    if (state.any(event.sameAs)) return;
    // A newer event about the same thing replaces the older one.
    final key = event.faultKey;
    final next = [
      event,
      for (final e in state)
        if (key == null || e.faultKey != key) e,
    ];
    if (next.length > _maxRetained) {
      // Truncating drops the oldest unresolved critical events. Surface the
      // overflow count so the banner can render a "+N earlier critical
      // events not shown" marker instead of silently losing them.
      final dropped = next.length - _maxRetained;
      next.removeRange(_maxRetained, next.length);
      _ref.read(runDashboardDroppedCriticalCountProvider.notifier).state +=
          dropped;
    }
    state = next;
  }

  void dismiss(RunDashboardEvent event) {
    if (!mounted) return;
    state = state.where((e) => !e.sameAs(event)).toList();
  }

  /// Drop the faults of the run once it goes on (resumed, or a new run
  /// started). What paused it has been dealt with; a red banner that still
  /// says "FAILED" over a Running header reads as a run in trouble.
  void clearRunFaults() {
    if (!mounted) return;
    if (!state.any((e) => e.isRunFault)) return;
    state = [
      for (final e in state)
        if (!e.isRunFault) e,
    ];
  }

  /// Drop the exposure failures a good frame answers: that camera's, and
  /// those no camera was named on. A good frame named on no camera answers
  /// them all.
  void clearExposureFaults(String? deviceId) {
    if (!mounted) return;
    bool answered(RunDashboardEvent e) {
      final key = e.faultKey;
      if (key == null || !key.startsWith(exposureFaultPrefix)) return false;
      return deviceId == null ||
          key == exposureFaultKeyOf(null) ||
          key == exposureFaultKeyOf(deviceId);
    }

    if (!state.any(answered)) return;
    state = [
      for (final e in state)
        if (!answered(e)) e,
    ];
  }

  /// Drop the entries about [faultKey], once that condition recovered.
  void clearFault(String faultKey) {
    if (!mounted) return;
    if (!state.any((e) => e.faultKey == faultKey)) return;
    state = [
      for (final e in state)
        if (e.faultKey != faultKey) e,
    ];
  }

  void clearAll() {
    if (!mounted) return;
    state = const [];
    // A full clear also resets the overflow marker — there is nothing left
    // for the dropped count to refer to.
    _ref.read(runDashboardDroppedCriticalCountProvider.notifier).state = 0;
  }
}

final runDashboardCriticalEventsProvider = StateNotifierProvider<
    RunDashboardCriticalEventsNotifier, List<RunDashboardEvent>>((ref) {
  return RunDashboardCriticalEventsNotifier(ref);
});

/// Count of oldest critical events dropped from
/// [runDashboardCriticalEventsProvider] once the retention cap is exceeded.
/// The banner renders a "+N earlier critical events not shown" marker so the
/// truncation is honest rather than silent. Reset on "Dismiss all".
final runDashboardDroppedCriticalCountProvider = StateProvider<int>((ref) => 0);

/// Cooldown between consecutive audible alerts so a storm of critical
/// events (e.g. a power loss that cascades into mount + camera + guider
/// disconnects in the same second) doesn't machine-gun-beep at the user.
const Duration _audibleAlertCooldown = Duration(seconds: 5);

/// True for the mount motion guard's faults, which the mount guard banner
/// shows.
bool _isMountGuardFault(sk_events.SkotiqEvent event) => switch (event.payload) {
      sk_events.EventPayload_Safety(field0: final v) =>
        v is sk_events.SafetyEvent_MountMotionFault ||
            v is sk_events.SafetyEvent_MountPositionUnknown,
      _ => false,
    };

/// True for the event that opens a run, which resets the per-run ledger of
/// already-escalated failure reasons.
bool _isSequencerRunStart(sk_events.SkotiqEvent event) {
  final payload = event.payload;
  return payload is sk_events.EventPayload_Sequencer &&
      payload.field0 is sk_events.SequencerEvent_Started;
}

/// True when [event] is the terminal `SequenceFailed` merely RESTATING a
/// reason this run already escalated, in which case the caller must not
/// escalate it a second time.
///
/// The native executor derives `SequenceFailed.error` by draining the
/// broadcast buffer for the last `InstructionFailed` and re-formatting it as
/// `"<node>: <message>"` (`executor/mod.rs: last_instruction_failure`) — the
/// byte-identical string the bridge already delivered as a mid-run
/// `SequencerEvent.Error`, and both payload variants are on the
/// `isCriticalEvent` allow-list. Matching on the reason text (rather than a
/// time window) is what
/// keeps this from swallowing a genuinely new failure: a terminal error the
/// run never announced mid-flight is still escalated, and the ledger is
/// per-run.
///
/// Recording happens here too, so the mid-run Error that IS escalated is
/// remembered for its own terminal restatement.
bool _isRestatedFailureReason(
  sk_events.SkotiqEvent event,
  Set<String> escalatedReasons,
) {
  final payload = event.payload;
  if (payload is! sk_events.EventPayload_Sequencer) return false;
  final sequencerEvent = payload.field0;
  final reason = sk_events.skotiqEventDisplayDetail(event);
  if (reason.isEmpty) return false;

  if (sequencerEvent is sk_events.SequencerEvent_Error) {
    escalatedReasons.add(reason);
    return false;
  }
  if (sequencerEvent is sk_events.SequencerEvent_Failed) {
    return escalatedReasons.contains(reason);
  }
  return false;
}

/// One critical event the operator must not miss, escalated once.
class RunCriticalAlert {
  const RunCriticalAlert({required this.event, required this.row});

  final sk_events.SkotiqEvent event;

  final RunDashboardEvent row;

  String get detail => row.message.isNotEmpty ? row.message : row.title;

  String get title => 'Critical · ${row.category}';
}

/// The critical events of the run, each once, as they arrive.
///
/// Reads the event history, decides which events are critical alerts (not
/// the operator's own Stop, not a terminal failure restating a reason the
/// run already raised) and keeps Tonight's banner
/// ([runDashboardCriticalEventsProvider]) up to date, including clearing a
/// run's faults once the run goes on. The alert sound
/// ([runCriticalAlertSoundProvider]) and the phone push
/// ([runCriticalAlertPushProvider]) listen to the stream it returns. Toasts
/// are not raised here: the error toast bridge already shows every backend
/// error on every screen.
///
/// An always-on service (`startup/always_on_services.dart`), so an alert
/// reaches the operator whichever screen is open.
final runCriticalAlertsProvider = Provider<Stream<RunCriticalAlert>>((ref) {
  final alerts = StreamController<RunCriticalAlert>.broadcast(sync: true);
  ref.onDispose(alerts.close);
  // Use ref.listen on the history so we react to new entries without
  // depending on the order or count of rebuilds.
  //
  // New entries are the ones at the front of the history that the previous
  // list did not hold, by identity. An id watermark would drop events on a
  // linked client, where the id is the host's millisecond timestamp.
  List<sk_events.SkotiqEvent> seen = const [];
  // Mid-run failure reasons this run has already escalated, so the terminal
  // event that restates one is not escalated a second time. See
  // [_isRestatedFailureReason].
  final escalatedSequencerFailureReasons = <String>{};

  ref.listen<List<sk_events.SkotiqEvent>>(
    eventHistoryProvider,
    (previous, next) {
      final known = Set<sk_events.SkotiqEvent>.identity()..addAll(seen);
      seen = next;
      if (next.isEmpty) return;
      // The history list is newest-first and only gains events at its front.
      final fresh = next.takeWhile((event) => !known.contains(event)).toList();
      if (fresh.isEmpty) return;

      // Process oldest-first so the most recent ends up at the head of
      // the notifier's state list.
      for (final event in fresh.reversed) {
        // An Info-severity event is never a critical alert, regardless of its
        // payload type. The Rust executor deliberately surfaces benign
        // runtime-config updates (e.g. `conditions_score`) with Info severity
        // but reuses the `SequencerEvent::Error` payload to avoid an FRB regen
        // (see native `RuntimeConfigUpdated`); isCriticalEvent keys off that
        // Error payload, so without this guard every 30s config tick would
        // raise a false "Sequencer error" banner and alerts.
        // A fresh run starts a fresh ledger of reasons. Checked ahead of the
        // severity/criticality gates because a run start is Info-severity and
        // is not itself a critical event.
        if (_isSequencerRunStart(event)) {
          escalatedSequencerFailureReasons.clear();
        }
        if (isRunContinuingEvent(event)) {
          ref
              .read(runDashboardCriticalEventsProvider.notifier)
              .clearRunFaults();
        }
        if (isGoodFrameEvent(event)) {
          ref
              .read(runDashboardCriticalEventsProvider.notifier)
              .clearExposureFaults(event.deviceId);
        }
        if (isSuccessfulFlipEvent(event)) {
          ref
              .read(runDashboardCriticalEventsProvider.notifier)
              .clearFault(meridianFlipFaultKey);
        }
        if (isRecoveryEndEvent(event)) {
          ref
              .read(runDashboardCriticalEventsProvider.notifier)
              .clearFault(recoveryFaultKey);
        }
        if (event.severity == sk_events.EventSeverity.info) continue;
        if (!sk_events.isCriticalEvent(event)) continue;
        if (_isRestatedFailureReason(event, escalatedSequencerFailureReasons)) {
          continue;
        }
        final row = runDashboardEventOf(event);
        // A mount guard fault has its own banner above this one, with the
        // operator's actions, until the mount is checked: listed here as
        // well it read twice. It still sounds below.
        if (!_isMountGuardFault(event)) {
          ref.read(runDashboardCriticalEventsProvider.notifier).add(row);
        }
        // An alert the host raised before this window linked to it is shown
        // with the night so far. It has already sounded and paged where it
        // was raised.
        if (ref.read(eventHistoryProvider.notifier).happenedEarlier(event)) {
          continue;
        }
        alerts.add(RunCriticalAlert(event: event, row: row));
      }
    },
    fireImmediately: true,
  );

  // A run seen to go from paused to running has been resumed, whether or not
  // this window saw the Resumed event: a linked client that joined while the
  // run was paused learns of the resume from the host's status.
  ref.listen<SequenceExecutionState>(sequenceExecutionStateProvider,
      (previous, next) {
    if (previous == SequenceExecutionState.paused &&
        next == SequenceExecutionState.running) {
      ref.read(runDashboardCriticalEventsProvider.notifier).clearRunFaults();
    }
    if (previous == SequenceExecutionState.recovering &&
        next == SequenceExecutionState.running) {
      ref
          .read(runDashboardCriticalEventsProvider.notifier)
          .clearFault(recoveryFaultKey);
    }
  });
  return alerts.stream;
});

/// Plays the alert sound for each critical alert (Settings: audible alerts),
/// at most once per [_audibleAlertCooldown].
final runCriticalAlertSoundProvider = Provider<void>((ref) {
  DateTime? lastAlertAt;
  final subscription = ref.watch(runCriticalAlertsProvider).listen((alert) {
    final sound = CriticalAlertPolicy(
      ref.read(appSettingsProvider).valueOrNull,
    ).sound;
    if (sound == null) return;
    final now = DateTime.now();
    final last = lastAlertAt;
    if (last != null && now.difference(last) < _audibleAlertCooldown) return;
    lastAlertAt = now;
    ref.read(loggingServiceProvider).info(
      'Critical alert sounded',
      source: 'RunCriticalAlerts',
      fields: {'sound': sound, 'alert': alert.row.title},
    );
    unawaited(
      ref.read(criticalAlertPlayerProvider).play(sound: sound).catchError(
            (Object error) => Log.debug(
              'Critical alert sound failed: $error',
              source: 'RunCriticalAlertSound',
            ),
          ),
    );
  });
  ref.onDispose(subscription.cancel);
});

/// Pages paired phones for each critical alert (Settings: push critical
/// alerts) that the notification router does not already push from the
/// event stream on its own; see [CriticalAlertPolicy.routerPagesItself].
final runCriticalAlertPushProvider = Provider<void>((ref) {
  final subscription = ref.watch(runCriticalAlertsProvider).listen((alert) {
    final policy = CriticalAlertPolicy(
      ref.read(appSettingsProvider).valueOrNull,
    );
    if (!policy.pages(whenUnloaded: true)) return;
    final paged = CriticalAlertPolicy.pageEvent(
      ref.read(notificationRouterProvider),
      alert.event,
      title: alert.title,
      body: alert.detail,
    );
    if (!paged) return;
    ref.read(loggingServiceProvider).info(
      'Critical alert sent to the phone push',
      source: 'RunCriticalAlerts',
      fields: {'title': alert.title, 'body': alert.detail},
    );
  });
  ref.onDispose(subscription.cancel);
});
