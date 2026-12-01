import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart' show loggingServiceProvider;

import 'live_activity_service.dart';
import 'package:skotiq_core/utils.dart';
import 'phone_run_snapshot.dart';

/// Bridges the run ([phoneRunSnapshotProvider]) to an iOS Live Activity: one
/// is shown from the moment the phone sees a run that has not settled (and
/// holds its plan) until the run settles, updated at most every
/// [_minUpdateInterval]. A phone that links or relaunches mid-run shows it
/// too. Elsewhere than iOS the controller does nothing.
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
  Timer? _pendingUpdateTimer;
  bool _disposed = false;

  /// ActivityKit's frequent-updates budget is shared across all activities
  /// the app owns.
  static const Duration _minUpdateInterval = Duration(seconds: 2);

  bool _starting = false;

  /// The plan whose run ActivityKit refused an activity; not asked again
  /// until that run settles.
  String? _refusedFor;

  void start() {
    if (!_platformIsIos) return;
    _ref.listen<PhoneRunSnapshot>(
      phoneRunSnapshotProvider,
      (_, _) => _sync(),
      fireImmediately: true,
    );
    _ref.listen<double?>(
      phoneRunHfrProvider,
      (_, _) => _sync(),
      fireImmediately: false,
    );
  }

  /// Brings the Live Activity in line with the run as it is now: shown while
  /// the run has not settled (a stop, its finalization or a failed cleanup
  /// included), ended with the outcome once it has.
  void _sync() {
    if (_disposed || _starting) return;
    final run = _ref.read(phoneRunSnapshotProvider);
    final shown = !run.exec.canStart;
    if (!shown) _refusedFor = null;
    if (_activityId == null) {
      final planId = run.planId;
      if (shown && planId != null && planId != _refusedFor) {
        unawaited(_startActivity());
      }
      return;
    }
    if (shown) {
      _scheduleUpdate();
    } else {
      unawaited(_endActivity());
    }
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
    if (sequenceId == null) return;
    _starting = true;
    try {
      final id = await _service.start(
        sequenceId: sequenceId,
        targetName: PhoneRunSnapshot.nativeText(run.target),
        state: liveActivityState(run, hfr: _ref.read(phoneRunHfrProvider)),
      );
      _activityId = id;
      _lastUpdateAt = DateTime.now();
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
      _refusedFor = sequenceId;
      return;
    } finally {
      _starting = false;
    }
    // The run may have moved on while ActivityKit answered.
    _sync();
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
      _lastUpdateAt = null;
    }
  }

  LoggingService get _logger {
    return _ref.read(loggingServiceProvider);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pendingUpdateTimer?.cancel();
    _pendingUpdateTimer = null;
    // The lock-screen banner must not outlive the controller.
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
      currentFilter: PhoneRunSnapshot.nativeText(run.filter),
      currentHfr: hfr,
      currentNodeName: PhoneRunSnapshot.nativeText(run.nodeName),
      jobState: run.jobState,
    );

/// Started with the app by `mobilePlatformServices`.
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
