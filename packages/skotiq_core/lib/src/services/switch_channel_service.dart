import '../providers/async_scope.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge_api;

import '../backend/skotiq_backend.dart';
import '../models/equipment/equipment_models.dart' show DeviceConnectionState;
import '../providers/equipment_provider.dart';
import 'device_exceptions.dart';
import '../errors/error_text.dart';
import '../models/backend/event_types.dart' show EventSeverity;
import '../models/notification/notification_categories.dart';
import 'notification/notification_router.dart';
import '../backend/remote_host.dart';
import '../backend/network_backend.dart';
import '../providers/logging_service_provider.dart';

/// Type alias for the switch-bridge `apiSwitchGetMax` shim used by
/// [SwitchChannelService.refreshChannels]. Tests override the static
/// hook below to avoid loading the native bridge.
typedef SwitchBridgeGetMaxFn = Future<int> Function(String deviceId);

/// Type alias for the switch-bridge name fetch.
typedef SwitchBridgeGetNameFn =
    Future<String> Function(String deviceId, int switchId);

/// Type alias for the switch-bridge boolean read.
typedef SwitchBridgeGetStateFn =
    Future<bool> Function(String deviceId, int switchId);

/// Type alias for the switch-bridge boolean write.
typedef SwitchBridgeSetStateFn =
    Future<void> Function(String deviceId, int switchId, bool state);

/// Type aliases for the complete channel-capability read, the live value
/// read and the analog write.
typedef SwitchBridgeGetCapabilitiesFn =
    Future<bridge_api.SwitchCapabilities> Function(String deviceId);
typedef SwitchBridgeGetValueFn =
    Future<double> Function(String deviceId, int switchId);
typedef SwitchBridgeSetValueFn =
    Future<void> Function(String deviceId, int switchId, double value);

/// Owns the per-channel switch-device refresh + write paths, and the
/// switch-bridge testable seam (four static function pointers plus the
/// backend-bypass flag).
///
/// `DeviceService` instantiates one per instance and keeps thin public
/// delegators (`refreshSwitchChannels` / `setSwitchChannel`) for its call sites.
/// That delegator owns its `_trackInFlight` quiesce accounting; this service
/// does not touch that state.
///
/// ## Testable seam
///
/// The bridge branch is normally taken only when the backend owns the device
/// bridge, which `MockBackend` does not. Tests set
/// [switchBridgeBypassBackendCheck] = true and override the four
/// function-pointer hooks so the bridge calls are intercepted without
/// changing the backend type-check used in production.
///
/// MUST call [resetHooks] in `tearDown` to avoid leaking state between
/// tests.
class SwitchChannelService {
  /// [hostDevices] is the linked host's, or null where the switch is this
  /// process's own.
  /// [notices] is the router a failed channel read or write is told
  /// through; null tells nothing.
  SwitchChannelService({
    required Ref ref,
    required SkotiqBackend backend,
    HostDeviceControl? hostDevices,
    NotificationRouter Function()? notices,
  }) : _ref = ref,
       _backend = backend,
       _hostDevices = hostDevices,
       _notices = notices;

  final Ref _ref;
  final SkotiqBackend _backend;
  final HostDeviceControl? _hostDevices;
  final NotificationRouter Function()? _notices;
  int _refreshGeneration = 0;

  bool _stillOwnsDevice(String deviceId) {
    try {
      final current = _ref.read(switchStateProvider);
      return _ref.backendScopeOver(_backend).isCurrent &&
          current.connectionState == DeviceConnectionState.connected &&
          current.deviceId == deviceId;
    } on Object {
      return false;
    }
  }

  /// True when channel reads and writes go through the device bridge in this
  /// process rather than to a linked host.
  bool get _usesBridge =>
      _backend.ownsDeviceBridge || switchBridgeBypassBackendCheck;

  bool _stillOwnsRefresh(int generation, String deviceId) =>
      generation == _refreshGeneration && _stillOwnsDevice(deviceId);

  // Switch bridge hooks (testable seam)
  // Follow-up: the per-channel switch UI needs to call FFI even
  // when the test rig swaps in a MockBackend. A MockBackend does not own
  // the device bridge, so the actual `apiSwitch*` calls
  // would otherwise be skipped. Static function-pointer hooks let
  // tests swap in fakes for the bridge calls without touching the
  // backend type check. Production code calls
  // `switchBridge{GetMax,GetName,GetState,SetState}` instead of
  // `bridge_api.apiSwitch*` directly so the override is centralized.
  @visibleForTesting
  static SwitchBridgeGetMaxFn switchBridgeGetMax = (deviceId) =>
      bridge_api.apiSwitchGetMax(deviceId: deviceId);
  @visibleForTesting
  static SwitchBridgeGetNameFn switchBridgeGetName = (deviceId, switchId) =>
      bridge_api.apiSwitchGetName(deviceId: deviceId, switchId: switchId);
  @visibleForTesting
  static SwitchBridgeGetStateFn switchBridgeGetState = (deviceId, switchId) =>
      bridge_api.apiSwitchGetState(deviceId: deviceId, switchId: switchId);
  @visibleForTesting
  static SwitchBridgeSetStateFn switchBridgeSetState =
      (deviceId, switchId, state) => bridge_api.apiSwitchSetState(
        deviceId: deviceId,
        switchId: switchId,
        state: state,
      );
  @visibleForTesting
  static SwitchBridgeGetCapabilitiesFn switchBridgeGetCapabilities =
      (deviceId) => bridge_api.apiGetSwitchCapabilities(deviceId: deviceId);
  @visibleForTesting
  static SwitchBridgeGetValueFn switchBridgeGetValue = (deviceId, switchId) =>
      bridge_api.apiSwitchGetValue(deviceId: deviceId, switchId: switchId);
  @visibleForTesting
  static SwitchBridgeSetValueFn switchBridgeSetValue =
      (deviceId, switchId, value) => bridge_api.apiSwitchSetValue(
        deviceId: deviceId,
        switchId: switchId,
        value: value,
      );

  /// When true, [refreshChannels] and [setChannel] will call the bridge
  /// hooks above unconditionally instead of asking whether the backend owns
  /// the device bridge. Tests set this to true so MockBackend can stand in
  /// for the local backend.
  /// MUST remain false in production builds.
  @visibleForTesting
  static bool switchBridgeBypassBackendCheck = false;

  /// Reset switch bridge hooks to their production implementations.
  /// Call from `tearDown` in any test that overrode them.
  @visibleForTesting
  static void resetHooks() {
    switchBridgeBypassBackendCheck = false;
    switchBridgeGetMax = (deviceId) =>
        bridge_api.apiSwitchGetMax(deviceId: deviceId);
    switchBridgeGetName = (deviceId, switchId) =>
        bridge_api.apiSwitchGetName(deviceId: deviceId, switchId: switchId);
    switchBridgeGetState = (deviceId, switchId) =>
        bridge_api.apiSwitchGetState(deviceId: deviceId, switchId: switchId);
    switchBridgeSetState = (deviceId, switchId, state) =>
        bridge_api.apiSwitchSetState(
          deviceId: deviceId,
          switchId: switchId,
          state: state,
        );
    switchBridgeGetCapabilities = (deviceId) =>
        bridge_api.apiGetSwitchCapabilities(deviceId: deviceId);
    switchBridgeGetValue = (deviceId, switchId) =>
        bridge_api.apiSwitchGetValue(deviceId: deviceId, switchId: switchId);
    switchBridgeSetValue = (deviceId, switchId, value) =>
        bridge_api.apiSwitchSetValue(
          deviceId: deviceId,
          switchId: switchId,
          value: value,
        );
  }

  /// Refresh the cached channel snapshot for the currently-connected
  /// switch device.
  ///
  /// Polls `api_switch_get_max`, then `api_switch_get_name` +
  /// `api_switch_get_state` for each channel, and stores the result on
  /// the [switchStateProvider]. Per-channel name/state fetches that
  /// individually fail fall back to a generated "Channel N" label and
  /// `false` state so a single misbehaving channel never blocks the
  /// whole panel; the failure is logged via the LoggingService.
  ///
  /// No-op when there is no connected switch device. No-op (but logs a
  /// warning) when running against a non-Ffi backend, because there is
  /// no remote REST endpoint for per-channel switch reads yet.
  ///
  /// Errors at the top-level (e.g. `apiSwitchGetMax` throws) are told to
  /// the operator and rethrown so an explicit refresh
  /// control can remain retryable instead of reporting a false success.
  Future<void> refreshChannels() async {
    final generation = ++_refreshGeneration;
    final notifier = _ref.read(switchStateProvider.notifier);
    final state = _ref.read(switchStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null || deviceId.isEmpty) return;
    if (state.connectionState != DeviceConnectionState.connected) return;
    if (!_stillOwnsRefresh(generation, deviceId)) return;

    if (!_usesBridge) {
      // Remote path: a tablet/desktop talking to the headless appliance reads
      // channels over REST (`GET /api/switch/status?deviceId=`) instead of the
      // FFI bridge. Without this branch the per-channel panel stays empty on a
      // remote client even though the rig has a switch device connected.
      final host = _hostDevices;
      if (host != null) {
        await _refreshChannelsRemote(host, deviceId, notifier, generation);
        return;
      }
      logSafely(
        _ref,
        (logger) => logger.warning(
          'refreshSwitchChannels skipped: unsupported backend '
          '(device=$deviceId).',
          source: 'SwitchChannelService',
        ),
      );
      return;
    }

    try {
      // The capability snapshot is the only local API that distinguishes a
      // boolean relay from an analog/PWM channel and carries range, step,
      // description and writeability. Prefer it so the UI does not turn a dew
      // heater into a misleading on/off switch.
      try {
        final capabilities = await switchBridgeGetCapabilities(deviceId);
        if (!_stillOwnsRefresh(generation, deviceId)) return;
        final channels = capabilities.switches;
        final values = <double>[];
        for (final channel in channels) {
          values.add(await switchBridgeGetValue(deviceId, channel.index));
          if (!_stillOwnsRefresh(generation, deviceId)) return;
        }
        notifier.setChannels(
          count: channels.length,
          names: [for (final channel in channels) channel.name],
          states: [
            for (final (i, channel) in channels.indexed)
              channel.isBoolean
                  ? values[i] > 0.5
                  : values[i] >
                        channel.minValue +
                            ((channel.maxValue - channel.minValue) / 2),
          ],
          descriptions: [for (final channel in channels) channel.description],
          isBoolean: [for (final channel in channels) channel.isBoolean],
          values: values,
          minValues: [for (final channel in channels) channel.minValue],
          maxValues: [for (final channel in channels) channel.maxValue],
          steps: [for (final channel in channels) channel.step],
          canWrite: [for (final channel in channels) channel.canWrite],
          refreshedAt: DateTime.now(),
        );
        return;
      } catch (error) {
        if (!_stillOwnsRefresh(generation, deviceId)) return;
        // Some older drivers cannot produce a complete capabilities object.
        // Fall back to the boolean API so existing relay control remains
        // available, but log that the richer metadata was unavailable.
        logSafely(
          _ref,
          (logger) => logger.warning(
            'Switch channel read failed for $deviceId; falling back to '
            'boolean channels: $error',
            source: 'SwitchChannelService',
          ),
        );
      }

      final count = await switchBridgeGetMax(deviceId);
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      final names = <String>[];
      final states = <bool>[];
      for (var i = 0; i < count; i++) {
        String name;
        try {
          name = await switchBridgeGetName(deviceId, i);
          if (!_stillOwnsRefresh(generation, deviceId)) return;
        } catch (e) {
          if (!_stillOwnsRefresh(generation, deviceId)) return;
          // Per-channel label fetch failed — fall back to a generated
          // label so the row still renders. The state below is the
          // load-bearing data; an opaque label is acceptable.
          logSafely(
            _ref,
            (logger) => logger.warning(
              'Switch channel name fetch failed for $deviceId#$i: $e',
              source: 'SwitchChannelService',
            ),
          );
          name = '';
        }
        bool on;
        try {
          on = await switchBridgeGetState(deviceId, i);
          if (!_stillOwnsRefresh(generation, deviceId)) return;
        } catch (e) {
          if (!_stillOwnsRefresh(generation, deviceId)) return;
          // Reading this channel failed — reuse the pre-refresh snapshot
          // rather than fabricating OFF for a channel that may be powered ON
          // (a dew heater or flat panel left on would otherwise render OFF and
          // invite the operator to toggle it the wrong way).
          logSafely(
            _ref,
            (logger) => logger.warning(
              'Switch channel state fetch failed for $deviceId#$i: $e',
              source: 'SwitchChannelService',
            ),
          );
          on = i < state.channelStates.length ? state.channelStates[i] : false;
        }
        names.add(name);
        states.add(on);
      }
      notifier.setChannels(
        count: count,
        names: names,
        states: states,
        descriptions: List.filled(count, ''),
        isBoolean: List.filled(count, true),
        values: [for (final on in states) on ? 1.0 : 0.0],
        minValues: List.filled(count, 0.0),
        maxValues: List.filled(count, 1.0),
        steps: List.filled(count, 1.0),
        canWrite: List.filled(count, true),
        refreshedAt: DateTime.now(),
      );
    } catch (e) {
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      logSafely(
        _ref,
        (logger) => logger.warning(
          'refreshSwitchChannels failed for $deviceId: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_refresh',
        'Failed to refresh switch channels: $e',
        EventSeverity.warning,
      );
      rethrow;
    }
  }

  /// Remote (NetworkBackend) variant of [refreshChannels]: reads the
  /// single-device switch snapshot over REST and stores it on the provider.
  /// Mirrors the FFI path's error handling (log + notice).
  Future<void> _refreshChannelsRemote(
    HostDeviceControl host,
    String deviceId,
    SwitchStateNotifier notifier,
    int generation,
  ) async {
    try {
      final status = await host.getSwitchStatus(deviceId: deviceId);
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      final raw = status['switches'];
      final switches = raw is List ? raw : const <dynamic>[];
      final names = <String>[];
      final states = <bool>[];
      final descriptions = <String>[];
      final isBoolean = <bool>[];
      final values = <double>[];
      final minValues = <double>[];
      final maxValues = <double>[];
      final steps = <double>[];
      final canWrite = <bool>[];
      for (final s in switches) {
        if (s is! Map) continue;
        final booleanChannel = s['type'] == 'boolean';
        final rawValue = s['value'];
        final value = rawValue is bool
            ? (rawValue ? 1.0 : 0.0)
            : (rawValue is num ? rawValue.toDouble() : 0.0);
        final min = booleanChannel
            ? 0.0
            : ((s['minValue'] as num?)?.toDouble() ?? 0.0);
        final max = booleanChannel
            ? 1.0
            : ((s['maxValue'] as num?)?.toDouble() ?? 1.0);
        names.add((s['name'] as String?) ?? '');
        descriptions.add((s['description'] as String?) ?? '');
        isBoolean.add(booleanChannel);
        values.add(value);
        minValues.add(min);
        maxValues.add(max);
        steps.add(
          booleanChannel ? 1.0 : ((s['step'] as num?)?.toDouble() ?? 0.0),
        );
        canWrite.add(s['canWrite'] != false);
        states.add(
          booleanChannel ? value > 0.5 : value > min + ((max - min) / 2),
        );
      }
      notifier.setChannels(
        count: names.length,
        names: names,
        states: states,
        descriptions: descriptions,
        isBoolean: isBoolean,
        values: values,
        minValues: minValues,
        maxValues: maxValues,
        steps: steps,
        canWrite: canWrite,
        refreshedAt: DateTime.now(),
      );
    } catch (e) {
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      logSafely(
        _ref,
        (logger) => logger.warning(
          'refreshSwitchChannels (remote) failed for $deviceId: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_refresh',
        'Failed to refresh switch channels: $e',
        EventSeverity.warning,
      );
      rethrow;
    }
  }

  /// Tell the operator a channel read or write failed, on the switch row,
  /// without letting a failure to tell mask the originating device fault.
  void _tellFailure(String operation, String message, EventSeverity severity) {
    final text = describeError(message, domain: ErrorDomain.device);
    final error = severity.index >= EventSeverity.error.index;
    try {
      _notices?.call().routeRendered(
        category: NotificationCategory.switchChannelFailed,
        title: error ? 'Switch Error' : 'Switch Warning',
        body: error ? text.full : text.message,
        severity: severity,
      );
    } on Object catch (tellError) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'Telling the $operation failure failed: $tellError',
          source: 'SwitchChannelService',
        ),
      );
    }
  }

  /// Toggle a single switch channel on or off.
  ///
  /// Calls the bridge synchronously and only updates the cached state
  /// after the bridge confirms success — optimistic updates would lie
  /// to the user about hardware state when a relay fails to engage.
  ///
  /// Throws [DeviceNotConnectedException] when no switch is connected.
  /// Bridge errors are told to the operator on the switch row
  /// and then rethrown so callers can react (e.g. a UI that wants to
  /// revert a switch widget's visual state).
  ///
  /// Note: this method does NOT participate in `DeviceService._trackInFlight`
  /// accounting; the public `DeviceService.setSwitchChannel` delegator wraps
  /// it in the facade's quiesce-tracking helper.
  Future<void> setChannel(int channelIndex, bool on) async {
    final notifier = _ref.read(switchStateProvider.notifier);
    final state = _ref.read(switchStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null ||
        deviceId.isEmpty ||
        state.connectionState != DeviceConnectionState.connected) {
      throw const DeviceNotConnectedException('switch');
    }
    if (channelIndex < 0 || channelIndex >= state.channelCount) {
      throw ArgumentError.value(
        channelIndex,
        'channelIndex',
        'Out of range for channelCount=${state.channelCount}',
      );
    }
    if (channelIndex < state.channelCanWrite.length &&
        !state.channelCanWrite[channelIndex]) {
      throw UnsupportedError('Switch channel $channelIndex is read-only.');
    }
    if (channelIndex < state.channelIsBoolean.length &&
        !state.channelIsBoolean[channelIndex]) {
      throw UnsupportedError(
        'Switch channel $channelIndex is analog; use setChannelValue.',
      );
    }
    if (!_stillOwnsDevice(deviceId)) {
      throw StateError('The active switch connection changed.');
    }

    if (!_usesBridge) {
      // Remote path: write the channel over REST (`POST /api/switch/set`).
      final host = _hostDevices;
      if (host != null) {
        try {
          await host.setSwitch(
            deviceId: deviceId,
            switchId: channelIndex,
            value: on,
          );
          if (_stillOwnsDevice(deviceId)) {
            notifier.setChannelState(channelIndex, on);
          }
        } catch (e) {
          logSafely(
            _ref,
            (logger) => logger.warning(
              'setSwitchChannel (remote) failed for $deviceId#$channelIndex '
              'on=$on: $e',
              source: 'SwitchChannelService',
            ),
          );
          _tellFailure(
            'switch_set_state',
            'Failed to set switch channel $channelIndex to '
                '${on ? "on" : "off"}: $e',
            EventSeverity.error,
          );
          rethrow;
        }
        return;
      }
      throw UnsupportedError(
        'setSwitchChannel is not supported on the current backend.',
      );
    }

    try {
      await switchBridgeSetState(deviceId, channelIndex, on);
      if (_stillOwnsDevice(deviceId)) {
        notifier.setChannelState(channelIndex, on);
      }
    } catch (e) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'setSwitchChannel failed for $deviceId#$channelIndex on=$on: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_set_state',
        'Failed to set switch channel $channelIndex to '
            '${on ? "on" : "off"}: $e',
        EventSeverity.error,
      );
      rethrow;
    }
  }

  /// Set an analog/PWM switch channel to a numeric value.
  ///
  /// Values are validated against the driver-advertised range before any
  /// hardware write. As with boolean channels, cached state changes only after
  /// the local bridge or remote host confirms success.
  Future<void> setChannelValue(int channelIndex, double value) async {
    final notifier = _ref.read(switchStateProvider.notifier);
    final state = _ref.read(switchStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null ||
        deviceId.isEmpty ||
        state.connectionState != DeviceConnectionState.connected) {
      throw const DeviceNotConnectedException('switch');
    }
    if (channelIndex < 0 || channelIndex >= state.channelCount) {
      throw ArgumentError.value(
        channelIndex,
        'channelIndex',
        'Out of range for channelCount=${state.channelCount}',
      );
    }
    if (!value.isFinite) {
      throw ArgumentError.value(value, 'value', 'Must be finite');
    }
    if (channelIndex < state.channelCanWrite.length &&
        !state.channelCanWrite[channelIndex]) {
      throw UnsupportedError('Switch channel $channelIndex is read-only.');
    }
    if (channelIndex < state.channelIsBoolean.length &&
        state.channelIsBoolean[channelIndex]) {
      throw UnsupportedError(
        'Switch channel $channelIndex is boolean; use setChannel.',
      );
    }
    final min = channelIndex < state.channelMinValues.length
        ? state.channelMinValues[channelIndex]
        : 0.0;
    final max = channelIndex < state.channelMaxValues.length
        ? state.channelMaxValues[channelIndex]
        : 1.0;
    if (value < min || value > max) {
      throw ArgumentError.value(
        value,
        'value',
        'Must be between $min and $max',
      );
    }
    if (!_stillOwnsDevice(deviceId)) {
      throw StateError('The active switch connection changed.');
    }

    final host = _hostDevices;
    try {
      if (host != null && !switchBridgeBypassBackendCheck) {
        await host.setSwitch(
          deviceId: deviceId,
          switchId: channelIndex,
          value: value,
        );
      } else if (_usesBridge) {
        await switchBridgeSetValue(deviceId, channelIndex, value);
      } else {
        throw UnsupportedError(
          'setSwitchChannelValue is not supported on the current backend.',
        );
      }
      if (_stillOwnsDevice(deviceId)) {
        notifier.setChannelValue(channelIndex, value);
      }
    } catch (error) {
      logSafely(
        _ref,
        (logger) => logger.warning(
          'setSwitchChannelValue failed for $deviceId#$channelIndex '
          'value=$value: $error',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_set_value',
        'Failed to set switch channel $channelIndex to $value: $error',
        EventSeverity.error,
      );
      rethrow;
    }
  }
}
