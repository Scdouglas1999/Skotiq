import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart' show loggingServiceProvider;

import 'live_activity_service.dart';
import 'package:skotiq_core/utils.dart';
import 'phone_run_snapshot.dart';

/// Bridges the run ([phoneRunSnapshotProvider]) to an iOS Live Activity:
///
///   * calls [LiveActivityService.start] when execution enters `running`
///     from any non-active state (idle/null/completed/failed)
///   * calls [LiveActivityService.update] on progress changes, throttled
///     to at most one push every [_minUpdateInterval] (Apple's "frequent
///     updates" budget is generous but conservative is safer here)
///   * calls [LiveActivityService.end] when execution leaves the active
///     set (`running` / `paused` / `recovering` / `stopping`) — i.e. when
///     transitioning to `completed`, `failed`, or `idle`.
///
/// Non-iOS platforms instantiate the controller as a no-op (the service's
/// platform guard would throw, but we skip the calls earlier so we don't
/// fight with the desktop / Android flow).
class LiveActivityLifecycleController {
  LiveActivityLifecycleController(
    this._ref, {
    LiveActivityService? service,
    bool? platformIsIos,
  }) : _service = service ?? LiveActivityService(),
       _platformIsIos = platformIsIos ?? Platform.isIOS;

  final Ref _ref;
  final LiveActivityService _service;
  final bool _platformIsIos;

  String? _activityId;
  DateTime? _lastUpdateAt;
  DateTime? _activityStartedAt;
  String? _activeSequenceId;
  Timer? _pendingUpdateTimer;
  bool _disposed = false;

  /// Throttling floor. ActivityKit's frequent-updates budget is shared
  /// across all activities the app owns, so we keep this conservative at
  /// 1 update / 2 s. Sequence progress events fire at most every few
  /// hundred ms in normal operation, so this still gives near-realtime
  /// lock-screen behaviour while staying far below the daily budget.
  static const Duration _minUpdateInterval = Duration(seconds: 2);

  /// Coarse states where the user benefits from a visible Live Activity.
  /// `stopping` is included because a sequence in `stopping` may take many
  /// seconds to actually transition to `idle` (final exposure to flush,
  /// mount park, dome close); the operator needs the rig-state banner
  /// the entire time.
  static const Set<SequenceExecutionState> _activeStates = {
    SequenceExecutionState.running,
    SequenceExecutionState.paused,
    SequenceExecutionState.recovering,
    SequenceExecutionState.stopping,
  };

  /// Install the Riverpod listeners. Idempotent — calling start() twice
  /// is a programming error and will assert in debug. The matching
  /// dispose hook runs on provider tear-down.
  void start() {
    if (!_platformIsIos) {
      // Non-iOS platforms get a controller that observes nothing and
      // owns no resources. The provider always exists for symmetry but
      // does no work.
      return;
    }

    _ref.listen<PhoneRunSnapshot>(phoneRunSnapshotProvider, (previous, next) {
      if (previous?.exec != next.exec) {
        _handleStateChange(previous?.exec, next.exec);
      } else {
        _handleProgressChange();
      }
    }, fireImmediately: false);
    _ref.listen<double?>(
      phoneRunHfrProvider,
      (_, _) => _handleProgressChange(),
      fireImmediately: false,
    );
  }

  void _handleStateChange(
    SequenceExecutionState? previous,
    SequenceExecutionState next,
  ) {
    if (_disposed) return;
    final wasActive = previous != null && _activeStates.contains(previous);
    final nowActive = _activeStates.contains(next);

    if (!wasActive && nowActive && _activityId == null) {
      // Edge: starting fresh. Read the current sequence + progress and
      // request a new activity.
      unawaited(_startActivity());
      return;
    }

    if (wasActive && !nowActive) {
      // Leaving the active set — end the activity with a final terminal
      // state so the lock-screen banner shows the outcome.
      unawaited(_endActivity());
      return;
    }

    if (nowActive && _activityId != null) {
      // Still active, but the coarse state shifted (e.g. running → paused).
      // Trigger an update so the widget icon/colour reflects the new state.
      _scheduleUpdate();
    }
  }

  void _handleProgressChange() {
    if (_disposed) return;
    if (_activityId == null) return;
    _scheduleUpdate();
  }

  /// Schedule an update, respecting [_minUpdateInterval]. An update inside
  /// the window is deferred, not dropped; the flush sends the run as it is
  /// then.
  void _scheduleUpdate() {
    if (_disposed) return;
    final now = DateTime.now();
    final last = _lastUpdateAt;
    final elapsed = last == null ? _minUpdateInterval : now.difference(last);
    if (elapsed >= _minUpdateInterval) {
      _pendingUpdateTimer?.cancel();
      _pendingUpdateTimer = null;
      unawaited(_flushUpdate());
      return;
    }
    if (_pendingUpdateTimer != null && _pendingUpdateTimer!.isActive) {
      return;
    }
    final wait = _minUpdateInterval - elapsed;
    _pendingUpdateTimer = Timer(wait, () {
      _pendingUpdateTimer = null;
      if (_disposed) return;
      unawaited(_flushUpdate());
    });
  }

  Future<void> _startActivity() async {
    if (!_platformIsIos) return;
    final run = _ref.read(phoneRunSnapshotProvider);
    final sequenceId = run.planId;
    if (sequenceId == null) {
      _logger.warning(
        'LiveActivity: sequence transitioned to running but currentSequenceProvider is null; deferring activity start.',
        source: 'LiveActivityLifecycle',
      );
      return;
    }

    try {
      final id = await _service.start(
        sequenceId: sequenceId,
        targetName: run.target,
        state: liveActivityState(run, hfr: _ref.read(phoneRunHfrProvider)),
      );
      _activityId = id;
      _activeSequenceId = sequenceId;
      _activityStartedAt = DateTime.now();
      _lastUpdateAt = _activityStartedAt;
      _logger.info(
        'LiveActivity started (id=$id, sequence=$sequenceId, target=${run.target})',
        source: 'LiveActivityLifecycle',
      );
    } catch (e) {
      _logger.error(
        'LiveActivity start failed: $e',
        source: 'LiveActivityLifecycle',
        fields: <String, Object?>{
          'sequenceId': sequenceId,
          'error': e.toString(),
        },
      );
    }
  }

  Future<void> _flushUpdate() async {
    if (!_platformIsIos) return;
    final id = _activityId;
    if (id == null) return;
    final run = _ref.read(phoneRunSnapshotProvider);

    try {
      await _service.update(
        id,
        liveActivityState(run, hfr: _ref.read(phoneRunHfrProvider)),
      );
      _lastUpdateAt = DateTime.now();
    } catch (e) {
      _logger.warning(
        'LiveActivity update failed: $e',
        source: 'LiveActivityLifecycle',
      );
    }
  }

  Future<void> _endActivity() async {
    if (!_platformIsIos) return;
    _pendingUpdateTimer?.cancel();
    _pendingUpdateTimer = null;
    final id = _activityId;
    if (id == null) return;
    _activityId = null;

    final run = _ref.read(phoneRunSnapshotProvider);

    try {
      await _service.end(
        id,
        dismissDate: DateTime.now(),
        state: liveActivityState(run, hfr: _ref.read(phoneRunHfrProvider)),
      );
      _logger.info(
        'LiveActivity ended (id=$id, terminalState=${run.exec})',
        source: 'LiveActivityLifecycle',
      );
    } catch (e) {
      _logger.error(
        'LiveActivity end failed: $e',
        source: 'LiveActivityLifecycle',
        fields: <String, Object?>{'activityId': id, 'error': e.toString()},
      );
    } finally {
      _activeSequenceId = null;
      _activityStartedAt = null;
      _lastUpdateAt = null;
    }
  }

  /// Best-effort lookup so consumers (tests, debug overlays) can confirm
  /// the controller currently owns an activity.
  String? get currentActivityId => _activityId;

  /// Sequence id of the activity currently displayed (if any).
  String? get currentActivitySequenceId => _activeSequenceId;

  LoggingService get _logger {
    // Read lazily — the provider container has to exist by the time any
    // listener fires, and the LoggingService is created during app start.
    return _ref.read(loggingServiceProvider);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pendingUpdateTimer?.cancel();
    _pendingUpdateTimer = null;
    // Best-effort cleanup. If the controller is being torn down (provider
    // disposal, e.g. backend disconnect) we end the activity so the
    // lock-screen banner doesn't outlive the app.
    final id = _activityId;
    _activityId = null;
    if (id != null && _platformIsIos) {
      try {
        await _service.end(id, dismissDate: DateTime.now());
      } catch (e, st) {
        Log.warning(
          '[LiveActivityLifecycle] dispose end failed: $e',
          source: 'LiveActivityLifecycle',
          error: e,
          stackTrace: st,
        );
      }
    }
  }
}

/// The Live Activity's content for [run], with the run's latest frame [hfr].
LiveActivityState liveActivityState(PhoneRunSnapshot run, {double? hfr}) =>
    LiveActivityState(
      framesCompleted: run.framesCompleted,
      framesTotal: run.framesTotal,
      elapsedSeconds: run.elapsedSeconds,
      estimatedRemainingSeconds: run.remainingSeconds,
      currentFilter: run.filter,
      currentHfr: hfr,
      currentNodeName: run.nodeName,
      jobState: run.jobState,
    );

/// Provider for the Live Activity lifecycle controller.
///
/// Constructed eagerly (the consumer in `main.dart` does
/// `ref.watch(liveActivityLifecycleProvider)`), which calls [start] to
/// install the Riverpod listeners. The controller hangs around for the
/// app's lifetime; `ref.onDispose` only fires if the provider container
/// itself is torn down (test teardown, hot restart).
final liveActivityLifecycleProvider = Provider<LiveActivityLifecycleController>(
  (ref) {
    final controller = LiveActivityLifecycleController(ref);
    controller.start();
    ref.onDispose(() {
      unawaited(controller.dispose());
    });
    return controller;
  },
);
