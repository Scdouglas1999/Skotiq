import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' show HeartbeatStatus;

import '../providers/device_heartbeat_health_provider.dart';
import '../providers/logging_service_provider.dart';

/// Routes native heartbeat events to [deviceHeartbeatHealthProvider].
///
/// The native device manager starts a device's heartbeat when it connects,
/// at the per-type policy (`bridge/src/device_manager/policy.rs`), and stops
/// it when it disconnects; nothing here starts or stops one.
///
/// Every dispatch is wrapped in a fail-soft try/catch: the heartbeat
/// indicator is strictly cosmetic relative to the connection and error
/// events that share the same EventBus, and a mid-disposal provider read
/// must not propagate up the device-event router.
class DeviceHeartbeatRouter {
  DeviceHeartbeatRouter({required Ref ref}) : _ref = ref;

  final Ref _ref;

  /// Apply a `HeartbeatStarted` event to the provider.
  void onHeartbeatStarted(String deviceId) {
    if (deviceId.isEmpty) return;
    _safeApply(
      contextTag: 'heartbeat-started',
      apply: (notifier) => notifier.applyHeartbeatStarted(deviceId: deviceId),
    );
  }

  /// Apply a `HeartbeatStatusChanged` event to the provider.
  void onStatusChanged({
    required String deviceId,
    required HeartbeatStatus status,
    required int consecutiveFailures,
    required int? lastRttMs,
  }) {
    if (deviceId.isEmpty) return;
    _safeApply(
      contextTag: 'heartbeat-status',
      apply: (notifier) => notifier.applyStatusEvent(
        deviceId: deviceId,
        status: status,
        consecutiveFailures: consecutiveFailures,
        lastRttMs: lastRttMs,
      ),
    );
  }

  /// Apply a `HeartbeatReconnecting` event to the provider.
  void onReconnecting({
    required String deviceId,
    required int attempt,
    required int maxAttempts,
  }) {
    if (deviceId.isEmpty) return;
    _safeApply(
      contextTag: 'heartbeat-reconnecting',
      apply: (notifier) => notifier.applyReconnecting(
        deviceId: deviceId,
        attempt: attempt,
        maxAttempts: maxAttempts,
      ),
    );
  }

  /// Apply a `HeartbeatReconnected` event to the provider.
  void onReconnected({required String deviceId, required int afterAttempts}) {
    if (deviceId.isEmpty) return;
    _safeApply(
      contextTag: 'heartbeat-reconnected',
      apply: (notifier) => notifier.applyReconnected(
        deviceId: deviceId,
        afterAttempts: afterAttempts,
      ),
    );
  }

  /// Show [deviceId] as reconnecting while the native reconnection loop
  /// works on it. The native side defines `HeartbeatReconnecting` but never
  /// publishes it, so the app lights the indicator from the
  /// heartbeat-loss disconnect it does see. No attempt count is known, so the
  /// tooltip shows none.
  void surfaceReconnecting({required String deviceId}) {
    if (deviceId.isEmpty) return;
    _safeApply(
      contextTag: 'heartbeat-surface-reconnecting',
      apply: (notifier) => notifier.applyReconnecting(
        deviceId: deviceId,
        attempt: 0,
        maxAttempts: 0,
      ),
    );
  }

  /// Clear the heartbeat-health entry for [deviceId] so its per-card
  /// indicator falls back to the gray "unknown" baseline. Called from
  /// `HeartbeatStopped` and from the Disconnected event handler.
  void clearDevice(String deviceId) {
    if (deviceId.isEmpty) return;
    try {
      _ref.read(deviceHeartbeatHealthProvider.notifier).clearDevice(deviceId);
    } on Object catch (e) {
      logSafely(
        _ref,
        (l) => l.warning('Heartbeat provider clear failed for $deviceId: $e'),
      );
    }
  }

  void _safeApply({
    required String contextTag,
    required void Function(DeviceHeartbeatHealthNotifier notifier) apply,
  }) {
    try {
      final notifier = _ref.read(deviceHeartbeatHealthProvider.notifier);
      apply(notifier);
    } on Object catch (e) {
      logSafely(
        _ref,
        (l) =>
            l.warning('Heartbeat provider dispatch failed ($contextTag): $e'),
      );
    }
  }
}
