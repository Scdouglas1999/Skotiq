import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/skotiq_backend.dart';
import '../models/backend/backend_types.dart';
import '../models/notification/notification_categories.dart'
    show NotificationCategory;
import '../providers/equipment/device_slots.dart' show DeviceTypeSlot;
import '../providers/logging_service_provider.dart';
import 'notification/notification_router.dart' show NotificationRouter;

/// What the app does around a lost device. The reconnecting itself is the
/// native heartbeat's (every device type on the imaging host), and what a
/// lost device does to a run is the run's: this passes the device events on
/// and tells the operator. A linked client leaves its host's devices to the
/// host.
///
/// Owns:
///   * the user-initiated-disconnect debounce, so the Disconnected a manual
///     disconnect causes is not read as a lost device,
///   * the "Reconnecting" indicator for a device the native side reconnects
///     (it publishes no event of its own for that),
///   * telling the operator when the checkpoint the run writes for a lost
///     device was not saved.
class DeviceReconnectCoordinator {
  DeviceReconnectCoordinator({
    required Ref ref,
    required SkotiqBackend backend,
    required bool hostOwnsRecovery,
    required void Function(String deviceId) surfaceReconnecting,
    NotificationRouter Function()? notices,
  }) : _ref = ref,
       _notices = notices,
       _backend = backend,
       _hostOwnsRecovery = hostOwnsRecovery,
       _surfaceReconnecting = surfaceReconnecting;

  final Ref _ref;
  final SkotiqBackend _backend;

  /// The notification router a failed checkpoint is told through; null tells
  /// nothing.
  final NotificationRouter Function()? _notices;

  /// On a companion the device events are the imaging host's, relayed. The
  /// host's run already answers the loss of its own devices, so the companion
  /// passes nothing on.
  final bool _hostOwnsRecovery;

  /// Drives the per-device heartbeat-health indicator into "reconnecting"
  /// (`DeviceHeartbeatRouter.surfaceReconnecting`).
  final void Function(String deviceId) _surfaceReconnecting;

  /// How long after a user-initiated disconnect we ignore Disconnected
  /// events for that device id (so the connection-down event the user
  /// just triggered does not read as a lost device).
  static const Duration userDisconnectSuppressDuration = Duration(seconds: 10);

  /// User-initiated disconnects are not device losses for a short while.
  final Set<String> _userInitiatedDisconnects = {};
  Timer? _userDisconnectDebounceTimer;

  /// Set during backend swap so stray Disconnected events against a backend
  /// that is mid-tear-down are not read as lost devices.
  bool _suppressAutoReconnect = false;

  /// Mark [deviceId] as a user-initiated disconnect and arm the debounce
  /// timer so any Disconnected event arriving in the next 10s is treated as
  /// expected.
  void markUserInitiatedDisconnect(String deviceId) {
    if (deviceId.isEmpty) {
      return;
    }
    _userInitiatedDisconnects.add(deviceId);
    _userDisconnectDebounceTimer?.cancel();
    _userDisconnectDebounceTimer = Timer(userDisconnectSuppressDuration, () {
      _userInitiatedDisconnects.clear();
      _userDisconnectDebounceTimer = null;
    });
  }

  bool isUserInitiatedDisconnect(String deviceId) {
    return _userInitiatedDisconnects.contains(deviceId);
  }

  /// A disconnect command failed before the backend acknowledged teardown.
  /// Remove the temporary suppression so a later loss of the still-connected
  /// device is not taken for the user's disconnect.
  void clearUserInitiatedDisconnect(String deviceId) {
    _userInitiatedDisconnects.remove(deviceId);
    if (_userInitiatedDisconnects.isEmpty) {
      _userDisconnectDebounceTimer?.cancel();
      _userDisconnectDebounceTimer = null;
    }
  }

  /// Wind down before a backend swap: clear debounce state and stop reading
  /// Disconnected events as lost devices.
  void prepareForBackendSwap() {
    _suppressAutoReconnect = true;
    _userInitiatedDisconnects.clear();
    _userDisconnectDebounceTimer?.cancel();
    _userDisconnectDebounceTimer = null;
  }

  /// [type]'s device at [deviceId] was lost. On the imaging host the native
  /// heartbeat reconnects it; this only shows it as reconnecting.
  void onDeviceLost(DeviceType type, String deviceId) {
    if (_suppressAutoReconnect || _hostOwnsRecovery) {
      return;
    }

    if (isUserInitiatedDisconnect(deviceId)) {
      logSafely(
        _ref,
        (logger) => logger.info(
          'Skipping auto-reconnect for user-initiated disconnect of '
          '${type.displayName} ($deviceId)',
          source: 'DeviceReconnectCoordinator',
        ),
      );
      return;
    }

    if (!_backend.nativeReconnectedDeviceTypes.contains(type)) return;
    _surfaceReconnecting(deviceId);
    logSafely(
      _ref,
      (logger) => logger.info(
        'Deferring reconnect of ${type.displayName} ($deviceId) to the '
        'native auto-reconnect engine',
        source: 'DeviceReconnectCoordinator',
      ),
    );
  }

  /// A [deviceType] device (its wire name) at [deviceId] was lost: the run
  /// decides what that does to it (a run under way writes a checkpoint and
  /// pauses for a lost camera or mount). A checkpoint that was not saved is
  /// told to the operator.
  Future<void> onDeviceDisconnected(String deviceType, String deviceId) async {
    if (_hostOwnsRecovery) return;
    final DeviceLossOutcome outcome;
    try {
      outcome = await _backend.sequencerDeviceLost(deviceType);
    } catch (e) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'The run was not told $deviceType ($deviceId) was lost: $e',
          source: 'DeviceReconnectCoordinator',
        ),
      );
      return;
    }
    if (outcome.checkpointError case final error?) {
      logSafely(
        _ref,
        (logger) => logger.error(
          'Failed to save checkpoint after critical $deviceType disconnect '
          '($deviceId): $error',
          source: 'DeviceReconnectCoordinator',
        ),
      );
      try {
        _notices?.call().routeRendered(
          category: NotificationCategory.checkpointFailed,
          title: 'Checkpoint Failed',
          body:
              'Failed to save a sequence checkpoint after $deviceType '
              'disconnected.',
          severity: EventSeverity.error,
        );
      } on Object {
        // A notice that fails must not hide the pause that follows.
      }
    }
    if (outcome.pauseError case final error?) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'Failed to pause sequence after critical $deviceType disconnect '
          '($deviceId): $error',
          source: 'DeviceReconnectCoordinator',
        ),
      );
    }
  }

  /// A [type] device at [deviceId] is connected again, whichever actor
  /// reconnected it: the run lifts the pause it placed for a lost camera or
  /// mount once both are back.
  Future<void> onAuthoritativeDeviceConnected(
    DeviceType type,
    String deviceId,
  ) async {
    if (_hostOwnsRecovery) return;
    try {
      await _backend.sequencerDeviceBack(type.slot.wireNames.first);
    } catch (e) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'Failed to resume sequence after reconnecting ${type.displayName}: '
          '$e',
          source: 'DeviceReconnectCoordinator',
        ),
      );
    }
  }
}
