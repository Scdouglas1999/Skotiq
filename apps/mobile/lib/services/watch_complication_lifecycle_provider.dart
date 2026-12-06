import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';

import 'watch_complication_service.dart';
import 'package:skotiq_core/utils.dart';
import 'phone_run_snapshot.dart';

/// Bridges the run ([phoneRunSnapshotProvider]) and the weather safety
/// state to the Apple Watch complication.
///
/// Publishes at most once per [_minPublishInterval], for WidgetKit's
/// reload-timeline budget. Elsewhere than iOS the controller does nothing.
class WatchComplicationLifecycleController {
  WatchComplicationLifecycleController(
    this._ref, {
    WatchComplicationService? service,
    DateTime Function()? now,
    bool? platformIsIos,
  }) : _service = service ?? WatchComplicationService(),
       _now = now ?? DateTime.now,
       _platformIsIos = platformIsIos ?? Platform.isIOS;

  final Ref _ref;
  final WatchComplicationService _service;
  final DateTime Function() _now;

  final bool _platformIsIos;

  DateTime? _lastPublishAt;
  Timer? _pendingPublishTimer;
  WatchComplicationSnapshot? _pendingSnapshot;
  WatchComplicationSnapshot? _lastPublishedSnapshot;
  bool _disposed = false;

  /// Throttle floor — one publish every 30 seconds, not the Live Activity's
  /// 2 s. The complication falls back to its own TimelineProvider refresh every
  /// 60 s, so a tighter push buys no freshness, and every push costs a
  /// `WidgetCenter.reloadAllTimelines()` that reschedules every widget the app
  /// provides. At 30 s "frame 12/120, weather clear" is still accurate to the
  /// operator: exposures run for minutes, dither pauses for tens of seconds.
  static const Duration _minPublishInterval = Duration(seconds: 30);

  void start() {
    if (!_platformIsIos) {
      return;
    }

    _ref.listen<PhoneRunSnapshot>(phoneRunSnapshotProvider, (previous, next) {
      _scheduleFromCurrentState();
    }, fireImmediately: true);

    _ref.listen<WeatherSafetyState>(weatherSafetyProvider, (previous, next) {
      _scheduleFromCurrentState();
    }, fireImmediately: false);
  }

  /// The complication's view of the run and the weather as they are now,
  /// not as they were when the listener that scheduled the publish fired.
  WatchComplicationSnapshot _buildSnapshot() {
    final run = _ref.read(phoneRunSnapshotProvider);
    final weather = weatherForComplication(_ref.read(weatherSafetyProvider));
    return WatchComplicationSnapshot(
      targetName: PhoneRunSnapshot.nativeText(run.target),
      framesCompleted: run.framesCompleted,
      framesTotal: run.framesTotal,
      currentFilter: PhoneRunSnapshot.nativeText(run.filter),
      jobState: run.jobState,
      weatherSafe: weather.safe,
      weatherLabel: weather.label,
    );
  }

  /// The complication's weather badge: a verdict only when one was reached
  /// from a reading. No evaluation yet, no link to the host, monitoring off
  /// and a fail mode passing missing data all have no verdict (null), and
  /// the label says which.
  @visibleForTesting
  static ({bool? safe, String label}) weatherForComplication(
    WeatherSafetyState state,
  ) {
    if (state.hostVerdictUnavailable || state.lastEvaluation == null) {
      return (safe: null, label: 'No reading');
    }
    if (!state.monitoringEnabled) {
      // A connected safety monitor still guards the run with monitoring off.
      return switch (state.safetyMonitorReading) {
        SafetySourceReading.safe => (safe: true, label: 'Safe'),
        SafetySourceReading.unsafe => (safe: false, label: 'Unsafe'),
        _ => (safe: null, label: 'Off'),
      };
    }
    if (state.safeWithoutData) return (safe: null, label: 'No data');
    return switch (state.status) {
      WeatherSafetyStatus.safe => (
        safe: true,
        label: _alertLabel(state.currentAlertLevel),
      ),
      WeatherSafetyStatus.unsafe => (
        safe: false,
        label: state.currentAlertLevel == AlertLevel.clear
            ? 'Unsafe'
            : _alertLabel(state.currentAlertLevel),
      ),
      WeatherSafetyStatus.snoozed => (safe: null, label: 'Snoozed'),
    };
  }

  static String _alertLabel(AlertLevel level) {
    switch (level) {
      case AlertLevel.clear:
        return 'Clear';
      case AlertLevel.watch:
        return 'Watch';
      case AlertLevel.warning:
        return 'Warning';
      case AlertLevel.critical:
        return 'Critical';
    }
  }

  /// Runs one schedule cycle, as a listener would.
  void scheduleFromCurrentStateForTest() {
    _scheduleFromCurrentState();
  }

  /// Sends [snapshot] through the throttle and publish path the listeners
  /// use, bypassing the platform guard and [_buildSnapshot].
  void submitSnapshotForTest(WatchComplicationSnapshot snapshot) {
    if (_disposed) return;
    if (_lastPublishedSnapshot == snapshot && _pendingPublishTimer == null) {
      return;
    }
    _pendingSnapshot = snapshot;
    _maybeFlush();
  }

  void _scheduleFromCurrentState() {
    if (_disposed) return;
    if (!_platformIsIos) return;

    final snapshot = _buildSnapshot();
    // Every publish costs a WidgetKit reload.
    if (_lastPublishedSnapshot == snapshot && _pendingPublishTimer == null) {
      return;
    }
    _pendingSnapshot = snapshot;
    _maybeFlush();
  }

  void _maybeFlush() {
    final now = _now();
    final last = _lastPublishAt;
    final elapsed = last == null ? _minPublishInterval : now.difference(last);
    if (elapsed >= _minPublishInterval) {
      _pendingPublishTimer?.cancel();
      _pendingPublishTimer = null;
      unawaited(_flush());
      return;
    }
    if (_pendingPublishTimer != null && _pendingPublishTimer!.isActive) {
      return;
    }
    final wait = _minPublishInterval - elapsed;
    _pendingPublishTimer = Timer(wait, () {
      _pendingPublishTimer = null;
      if (_disposed) return;
      unawaited(_flush());
    });
  }

  Future<void> _flush() async {
    if (_disposed) return;
    if (!_platformIsIos) return;
    final snapshot = _pendingSnapshot ?? _buildSnapshot();
    _pendingSnapshot = null;
    try {
      await _service.publish(snapshot);
      _lastPublishAt = _now();
      _lastPublishedSnapshot = snapshot;
    } catch (e, st) {
      // Not rethrown inside a Riverpod listener callback chain; the next
      // state change retries.
      Log.error(
        '[WatchComplicationLifecycle] publish failed: $e',
        source: 'WatchComplicationLifecycle',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pendingPublishTimer?.cancel();
    _pendingPublishTimer = null;
    _pendingSnapshot = null;
  }

  /// Last snapshot pushed to the host (or null if none yet).
  WatchComplicationSnapshot? get lastPublishedSnapshotForTest =>
      _lastPublishedSnapshot;

  /// Wall-clock time of the most recent publish (or null).
  DateTime? get lastPublishAtForTest => _lastPublishAt;

  /// True iff a publish is queued behind the throttle.
  bool get hasPendingTimerForTest =>
      _pendingPublishTimer != null && _pendingPublishTimer!.isActive;
}

/// Started with the app by `mobilePlatformServices`.
final watchComplicationLifecycleProvider =
    Provider<WatchComplicationLifecycleController>((ref) {
      final controller = WatchComplicationLifecycleController(ref);
      controller.start();
      ref.onDispose(() {
        unawaited(controller.dispose());
      });
      return controller;
    });
