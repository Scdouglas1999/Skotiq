import '../backend/skotiq_backend.dart';
import '../models/equipment/equipment_models.dart' show DeviceConnectionState;
import 'device_service/device_ports.dart';
import 'device_exceptions.dart';
import '../errors/error_text.dart';
import '../models/backend/event_types.dart' show EventSeverity;
import '../models/notification/notification_categories.dart';
import 'notification/notification_router.dart';
import '../backend/remote_host.dart';
import '../backend/network_backend.dart';

/// Owns the per-channel switch-device refresh and write paths: through the
/// switch driver of this process ([AccessoryDeviceBackend]) or the linked
/// host's switch routes.
///
/// `DeviceService` instantiates one per instance and keeps thin public
/// delegators (`refreshSwitchChannels` / `setSwitchChannel`) for its call sites.
/// That delegator owns its `_trackInFlight` quiesce accounting; this service
/// does not touch that state.
class SwitchChannelService {
  /// [hostDevices] is the linked host's, or null where the switch is this
  /// process's own.
  /// [notices] is the router a failed channel read or write is told
  /// through; null tells nothing.
  SwitchChannelService({
    required SwitchChannelPorts ports,
    required SkotiqBackend backend,
    HostDeviceControl? hostDevices,
    NotificationRouter Function()? notices,
  }) : _ports = ports,
       _backend = backend,
       _hostDevices = hostDevices,
       _driver = hostDevices == null && backend is AccessoryDeviceBackend
           ? backend as AccessoryDeviceBackend
           : null,
       _notices = notices;

  final SwitchChannelPorts _ports;
  final SkotiqBackend _backend;
  final HostDeviceControl? _hostDevices;

  /// The switch driver of this process, or null where the switch is the
  /// linked host's.
  final AccessoryDeviceBackend? _driver;
  final NotificationRouter Function()? _notices;
  int _refreshGeneration = 0;

  bool _stillOwnsDevice(String deviceId) {
    try {
      final current = _ports.switchState;
      return _ports.isCurrentBackend(_backend) &&
          current.connectionState == DeviceConnectionState.connected &&
          current.deviceId == deviceId;
    } on Object {
      return false;
    }
  }

  bool _stillOwnsRefresh(int generation, String deviceId) =>
      generation == _refreshGeneration && _stillOwnsDevice(deviceId);

  /// Refresh the cached channel snapshot for the currently-connected
  /// switch device.
  ///
  /// Reads the driver's channel descriptions and values (or the linked
  /// host's switch status) and stores them on the switch's state.
  /// A driver without a complete description is read channel by channel; a
  /// channel whose name or state cannot be read keeps an empty label or its
  /// previous state, so a single misbehaving channel never blocks the panel.
  ///
  /// No-op when there is no connected switch device, and (with a warning)
  /// when neither a driver nor a linked host is there.
  ///
  /// Errors at the top-level (e.g. `apiSwitchGetMax` throws) are told to
  /// the operator and rethrown so an explicit refresh
  /// control can remain retryable instead of reporting a false success.
  Future<void> refreshChannels() async {
    final generation = ++_refreshGeneration;
    final notifier = _ports.switchSink;
    final state = _ports.switchState;
    final deviceId = state.deviceId;
    if (deviceId == null || deviceId.isEmpty) return;
    if (state.connectionState != DeviceConnectionState.connected) return;
    if (!_stillOwnsRefresh(generation, deviceId)) return;

    final driver = _driver;
    if (driver == null) {
      final host = _hostDevices;
      if (host != null) {
        await _refreshChannelsRemote(host, deviceId, notifier, generation);
        return;
      }
      _ports.log(
        (logger) => logger.warning(
          'refreshSwitchChannels skipped: unsupported backend '
          '(device=$deviceId).',
          source: 'SwitchChannelService',
        ),
      );
      return;
    }

    try {
      // Only the channel description tells a boolean relay from an
      // analog/PWM channel and carries range, step, description and
      // writeability, so a dew heater is not shown as an on/off switch.
      try {
        final capabilities = await driver.readSwitchChannels(deviceId);
        if (!_stillOwnsRefresh(generation, deviceId)) return;
        final channels = capabilities.channels;
        final values = <double>[];
        for (final channel in channels) {
          values.add(await driver.readSwitchValue(deviceId, channel.index));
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
        _ports.log(
          (logger) => logger.warning(
            'Switch channel read failed for $deviceId; falling back to '
            'boolean channels: $error',
            source: 'SwitchChannelService',
          ),
        );
      }

      final count = await driver.switchChannelCount(deviceId);
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      final names = <String>[];
      final states = <bool>[];
      for (var i = 0; i < count; i++) {
        String name;
        try {
          name = await driver.switchChannelName(deviceId, i);
          if (!_stillOwnsRefresh(generation, deviceId)) return;
        } catch (e) {
          if (!_stillOwnsRefresh(generation, deviceId)) return;
          // Per-channel label fetch failed — fall back to a generated
          // label so the row still renders. The state below is the
          // load-bearing data; an opaque label is acceptable.
          _ports.log(
            (logger) => logger.warning(
              'Switch channel name fetch failed for $deviceId#$i: $e',
              source: 'SwitchChannelService',
            ),
          );
          name = '';
        }
        bool on;
        try {
          on = await driver.readSwitchState(deviceId, i);
          if (!_stillOwnsRefresh(generation, deviceId)) return;
        } catch (e) {
          if (!_stillOwnsRefresh(generation, deviceId)) return;
          // Reading this channel failed — reuse the pre-refresh snapshot
          // rather than fabricating OFF for a channel that may be powered ON
          // (a dew heater or flat panel left on would otherwise render OFF and
          // invite the operator to toggle it the wrong way).
          _ports.log(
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
      _ports.log(
        (logger) => logger.warning(
          'refreshSwitchChannels failed for $deviceId: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_refresh',
        'Failed to refresh switch channels',
        e,
        EventSeverity.warning,
      );
      rethrow;
    }
  }

  /// [refreshChannels] for a linked host's switch: one status read.
  Future<void> _refreshChannelsRemote(
    HostDeviceControl host,
    String deviceId,
    SwitchStateSink notifier,
    int generation,
  ) async {
    try {
      final status = await host.getSwitchStatus(deviceId: deviceId);
      if (!_stillOwnsRefresh(generation, deviceId)) return;
      // A channel the host could not read keeps its last reading, so a
      // powered heater or panel never shows as off; before it has one it
      // shows at the bottom of its range.
      final previous = _ports.switchState;
      double? lastValue(SwitchChannelReading channel) {
        final i = channel.id;
        if (previous.deviceId != deviceId ||
            i >= previous.channelValues.length ||
            i >= previous.channelNames.length ||
            previous.channelNames[i] != channel.name) {
          return null;
        }
        return previous.channelValues[i];
      }

      final names = <String>[];
      final states = <bool>[];
      final descriptions = <String>[];
      final isBoolean = <bool>[];
      final values = <double>[];
      final minValues = <double>[];
      final maxValues = <double>[];
      final steps = <double>[];
      final canWrite = <bool>[];
      for (final s in status.switches) {
        final booleanChannel = s.isBoolean;
        final value = s.reading ?? lastValue(s) ?? s.minValue;
        final min = s.minValue;
        final max = s.maxValue;
        names.add(s.name);
        descriptions.add(s.description);
        isBoolean.add(booleanChannel);
        values.add(value);
        minValues.add(min);
        maxValues.add(max);
        steps.add(s.step);
        canWrite.add(s.canWrite);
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
      _ports.log(
        (logger) => logger.warning(
          'refreshSwitchChannels (remote) failed for $deviceId: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_refresh',
        'Failed to refresh switch channels',
        e,
        EventSeverity.warning,
      );
      rethrow;
    }
  }

  /// Tell the operator a channel read or write failed, on the switch row,
  /// without letting a failure to tell mask the originating device fault.
  /// The body is [action] and what [failure] says happened, with what to do
  /// about it by the failure's kind.
  void _tellFailure(
    String operation,
    String action,
    Object failure,
    EventSeverity severity,
  ) {
    final described = describeError(failure, domain: ErrorDomain.device);
    final told = failureText(action, failure);
    final text = ErrorText(
      RegExp(r'[.!?]$').hasMatch(told) ? told : '$told.',
      suggestion: described.suggestion,
    );
    final error = severity.index >= EventSeverity.error.index;
    try {
      _notices?.call().routeRendered(
        category: NotificationCategory.switchChannelFailed,
        title: error ? 'Switch Error' : 'Switch Warning',
        body: error ? text.full : text.message,
        severity: severity,
      );
    } on Object catch (tellError) {
      _ports.log(
        (logger) => logger.warning(
          'Telling the $operation failure failed: $tellError',
          source: 'SwitchChannelService',
        ),
      );
    }
  }

  /// Toggle a single switch channel on or off.
  ///
  /// The cached state changes only after the driver or host confirms the
  /// write, so a relay that fails to engage is never shown as engaged.
  ///
  /// Throws [DeviceNotConnectedException] when no switch is connected.
  /// Write errors are told to the operator on the switch row
  /// and then rethrown so callers can react (e.g. a UI that wants to
  /// revert a switch widget's visual state).
  ///
  /// Note: this method does NOT participate in `DeviceService._trackInFlight`
  /// accounting; the public `DeviceService.setSwitchChannel` delegator wraps
  /// it in the facade's quiesce-tracking helper.
  Future<void> setChannel(int channelIndex, bool on) async {
    final notifier = _ports.switchSink;
    final state = _ports.switchState;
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

    final driver = _driver;
    if (driver == null) {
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
          _ports.log(
            (logger) => logger.warning(
              'setSwitchChannel (remote) failed for $deviceId#$channelIndex '
              'on=$on: $e',
              source: 'SwitchChannelService',
            ),
          );
          _tellFailure(
            'switch_set_state',
            'Failed to set switch channel $channelIndex to '
                '${on ? "on" : "off"}',
            e,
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
      await driver.writeSwitchState(deviceId, channelIndex, on);
      if (_stillOwnsDevice(deviceId)) {
        notifier.setChannelState(channelIndex, on);
      }
    } catch (e) {
      _ports.log(
        (logger) => logger.warning(
          'setSwitchChannel failed for $deviceId#$channelIndex on=$on: $e',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_set_state',
        'Failed to set switch channel $channelIndex to '
            '${on ? "on" : "off"}',
        e,
        EventSeverity.error,
      );
      rethrow;
    }
  }

  /// Set an analog/PWM switch channel to a numeric value.
  ///
  /// Values are validated against the driver-advertised range before any
  /// hardware write. As with boolean channels, cached state changes only after
  /// the driver or the linked host confirms success.
  Future<void> setChannelValue(int channelIndex, double value) async {
    final notifier = _ports.switchSink;
    final state = _ports.switchState;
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
    final driver = _driver;
    try {
      if (host != null) {
        await host.setSwitch(
          deviceId: deviceId,
          switchId: channelIndex,
          value: value,
        );
      } else if (driver != null) {
        await driver.writeSwitchValue(deviceId, channelIndex, value);
      } else {
        throw UnsupportedError(
          'setSwitchChannelValue is not supported on the current backend.',
        );
      }
      if (_stillOwnsDevice(deviceId)) {
        notifier.setChannelValue(channelIndex, value);
      }
    } catch (error) {
      _ports.log(
        (logger) => logger.warning(
          'setSwitchChannelValue failed for $deviceId#$channelIndex '
          'value=$value: $error',
          source: 'SwitchChannelService',
        ),
      );
      _tellFailure(
        'switch_set_value',
        'Failed to set switch channel $channelIndex to $value',
        error,
        EventSeverity.error,
      );
      rethrow;
    }
  }
}
