import '../../backend/skotiq_backend.dart';
import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/operation_type.dart';
import 'device_ports.dart';
import 'focuser_controller.dart';

/// The filter wheel's commands: change filter (then the filter's focus
/// offset) and write slot names, each verified against the wheel's status.
class FilterWheelController {
  FilterWheelController({
    required SkotiqBackend backend,
    required FilterWheelPorts ports,
    required FocuserController focuser,
    required bool Function() isAutofocusRunning,
  }) : _backend = backend,
       _ports = ports,
       _focuser = focuser,
       _isAutofocusRunning = isAutofocusRunning;

  final SkotiqBackend _backend;
  final FilterWheelPorts _ports;
  final FocuserController _focuser;
  final bool Function() _isAutofocusRunning;

  static const Duration _verifyTimeout = Duration(seconds: 60);
  static const Duration _verifyPollInterval = Duration(milliseconds: 250);

  bool _isCommandRunning = false;

  /// Bumped to retire the position verify in flight.
  int _verifyGeneration = 0;

  bool _disposed = false;

  void dispose() => _disposed = true;

  /// Stop verifying the change in flight: the wheel went away or the
  /// connection changed.
  void cancelVerify() => _verifyGeneration++;

  /// Change to [position], then apply that filter's focus offset.
  /// [requireFocusOffset] makes a failed offset fail the change;
  /// [allowDuringAutofocus] is autofocus's own filter change.
  Future<void> setPosition(
    int position, {
    bool requireFocusOffset = false,
    bool allowDuringAutofocus = false,
  }) => _setFilterWheelPosition(
    position,
    requireFocusOffset: requireFocusOffset,
    allowDuringAutofocus: allowDuringAutofocus,
  );

  Future<void> setNames(List<String> names) => _setFilterWheelNames(names);

  /// Write the profile's or session's filter names to a wheel that just
  /// connected reporting [driverNames].
  Future<void> syncNamesToDriver(List<String> driverNames) =>
      _syncFilterNamesToDriver(driverNames);

  /// The connected filter wheel's id. An active profile is connection
  /// intent, not permission to command disconnected hardware.
  Future<String?> _getFilterWheelDeviceId() async =>
      _ports.connectedDeviceId(DeviceType.filterWheel);

  bool _isStillConnectedToFilterWheel(String deviceId) =>
      _ports.isStillConnectedTo(DeviceType.filterWheel, deviceId);

  /// Set filter wheel position
  ///
  /// Changes the filter wheel to the specified position and automatically
  /// applies focus offset if configured for the selected filter.
  Future<void> _setFilterWheelPosition(
    int position, {
    bool requireFocusOffset = false,
    bool allowDuringAutofocus = false,
  }) async {
    if (position < 0) {
      throw ArgumentError.value(position, 'position', 'Must be non-negative');
    }
    final initialState = _ports.filterWheel;
    if (initialState.connectionState != DeviceConnectionState.connected ||
        initialState.deviceId == null ||
        initialState.deviceId!.isEmpty) {
      throw Exception('No filter wheel connected');
    }
    if (_isAutofocusRunning() && !allowDuringAutofocus) {
      throw StateError(
        'Cannot change filters manually while autofocus is running.',
      );
    }
    if (_isCommandRunning || initialState.isMoving) {
      throw StateError('Another filter wheel command is already in progress.');
    }
    if (initialState.filterNames.isNotEmpty &&
        position >= initialState.filterNames.length) {
      throw RangeError.range(
        position,
        0,
        initialState.filterNames.length - 1,
        'position',
      );
    }

    _isCommandRunning = true;
    final deviceId = await _getFilterWheelDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isCommandRunning = false;
      throw Exception('No filter wheel connected');
    }

    final filterWheelNotifier = _ports.filterWheelSink;
    final operationsNotifier = _ports.operations;

    final filterWheelState = _ports.filterWheel;
    final filterNames = filterWheelState.filterNames;
    final filterName = position >= 0 && position < filterNames.length
        ? filterNames[position]
        : 'Position $position';

    filterWheelNotifier.setMoving(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.filterChange,
      description: 'Changing filter to $filterName',
    );

    var commandWasSent = false;
    var hardwareStillMoving = false;
    try {
      FilterWheelCapabilities? capabilities;
      try {
        capabilities = await _backend.getFilterWheelCapabilities(deviceId);
      } catch (e) {
        // Older drivers may not expose capabilities; the status/command path
        // remains authoritative in that case. Logged because losing it also
        // loses the positionCount range check below, so an out-of-range slot
        // would reach the driver instead of being rejected here.
        _ports.log(
          (l) => l.info(
            'Filter wheel $deviceId capability lookup failed; the slot-count '
            'range check will be skipped for this move: $e',
            source: 'DeviceService',
          ),
        );
      }
      if (!_isStillConnectedToFilterWheel(deviceId)) {
        throw StateError(
          'Filter wheel connection changed; command was not sent.',
        );
      }
      final positionCount = capabilities?.positionCount ?? 0;
      if (positionCount > 0 && position >= positionCount) {
        throw RangeError.range(position, 0, positionCount - 1, 'position');
      }

      _ports.logger.debug(
        'Changing filter wheel $deviceId to $filterName '
        '(position $position)',
        source: 'DeviceService',
      );
      final verifyGeneration = ++_verifyGeneration;
      await _backend.filterWheelSetPosition(deviceId, position);
      commandWasSent = true;

      await _verifyFilterWheelPosition(
        deviceId: deviceId,
        expectedPosition: position,
        filterNames: filterNames,
        generation: verifyGeneration,
      );

      // Apply focus offset only after position is verified.
      if (position >= 0 && position < filterNames.length) {
        await _focuser.applyFilterOffset(
          filterNames[position],
          rethrowOnFailure: requireFocusOffset,
        );
      }
    } catch (e) {
      if (commandWasSent) {
        hardwareStillMoving = await _recoverFilterWheelMovingState(
          deviceId,
          filterWheelNotifier,
        );
      }
      rethrow;
    } finally {
      _isCommandRunning = false;
      if (!hardwareStillMoving) {
        filterWheelNotifier.setMoving(false);
      }
      operationsNotifier.completeOperation(
        OperationType.filterChange,
        operationId: operationId,
      );
    }
  }

  Future<void> _setFilterWheelNames(List<String> names) async {
    final state = _ports.filterWheel;
    final deviceId = state.connectionState == DeviceConnectionState.connected
        ? state.deviceId
        : null;
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No filter wheel connected');
    }
    if (_isAutofocusRunning()) {
      throw StateError(
        'Cannot rename filter slots while autofocus is running.',
      );
    }
    if (_isCommandRunning || state.isMoving) {
      throw StateError('Another filter wheel command is already in progress.');
    }

    final normalized = names.map((name) => name.trim()).toList(growable: false);
    if (normalized.isEmpty || normalized.any((name) => name.isEmpty)) {
      throw ArgumentError('Every filter wheel slot must have a name.');
    }

    _isCommandRunning = true;
    try {
      FilterWheelCapabilities? capabilities;
      try {
        capabilities = await _backend.getFilterWheelCapabilities(deviceId);
      } catch (e) {
        // Capability lookup is advisory for older drivers, but losing it also
        // drops the canSetFilterNames guard and falls back to the cached slot
        // count for the length check, so record that we are writing blind.
        _ports.log(
          (l) => l.info(
            'Filter wheel $deviceId capability lookup failed; writing slot '
            'names without the driver canSetFilterNames guard: $e',
            source: 'DeviceService',
          ),
        );
      }
      if (!_isStillConnectedToFilterWheel(deviceId)) {
        throw StateError(
          'Filter wheel connection changed; names were not written.',
        );
      }
      if (capabilities != null && !capabilities.canSetFilterNames) {
        throw UnsupportedError(
          'This filter wheel does not support changing slot names.',
        );
      }
      final expectedCount =
          capabilities?.positionCount ??
          (state.filterNames.isNotEmpty ? state.filterNames.length : 0);
      if (expectedCount > 0 && normalized.length != expectedCount) {
        throw ArgumentError(
          'Expected $expectedCount filter names, got ${normalized.length}.',
        );
      }

      await _backend.filterWheelSetNames(deviceId, normalized);
      if (!_isStillConnectedToFilterWheel(deviceId)) {
        throw StateError(
          'Filter wheel connection changed after names were written.',
        );
      }
      _ports.filterWheelSink.setConnected(filterNames: normalized);
    } finally {
      _isCommandRunning = false;
    }
  }

  /// Sync filter names from the active equipment profile or session to the
  /// native driver after a filter wheel connects.
  ///
  /// Filter names are resolved in this priority order:
  /// 1. Active profile filter names (if profile exists and has filter names)
  /// 2. Session filter names (if set via sessionFilterNamesProvider)
  /// 3. Driver-reported names (no sync needed, already set)
  Future<void> _syncFilterNamesToDriver(List<String> driverNames) async {
    final logger = _ports.logger;

    try {
      // Priority 1: Check active profile filter names
      final activeProfile = _ports.activeProfile;
      if (activeProfile != null && activeProfile.filterNames.isNotEmpty) {
        final profileFilterNames = activeProfile.filterNames;
        logger.debug(
          'Profile has ${profileFilterNames.length} filter names; '
          'driver has ${driverNames.length} slots',
          source: 'DeviceService',
        );

        // Pad or trim profile names to match the wheel's actual slot count
        final List<String> syncedNames;
        if (profileFilterNames.length < driverNames.length) {
          syncedNames = [
            ...profileFilterNames,
            ...driverNames.sublist(profileFilterNames.length),
          ];
          logger.debug(
            'Padded profile filter names to ${syncedNames.length}: '
            '$syncedNames',
            source: 'DeviceService',
          );
        } else if (profileFilterNames.length > driverNames.length &&
            driverNames.isNotEmpty) {
          syncedNames = profileFilterNames.sublist(0, driverNames.length);
        } else {
          syncedNames = profileFilterNames;
        }

        await _setFilterWheelNames(syncedNames);
        logger.debug(
          'Profile filter names synced: $syncedNames',
          source: 'DeviceService',
        );
        return;
      }

      // Priority 2: Check session filter names
      final sessionFilterNames = _ports.sessionFilterNames;
      if (sessionFilterNames != null && sessionFilterNames.isNotEmpty) {
        logger.debug(
          'Session has ${sessionFilterNames.length} filter names; '
          'driver has ${driverNames.length} slots',
          source: 'DeviceService',
        );

        // Pad or trim session names to match the wheel's actual slot count
        final List<String> syncedNames;
        if (sessionFilterNames.length < driverNames.length) {
          syncedNames = [
            ...sessionFilterNames,
            ...driverNames.sublist(sessionFilterNames.length),
          ];
        } else if (sessionFilterNames.length > driverNames.length &&
            driverNames.isNotEmpty) {
          syncedNames = sessionFilterNames.sublist(0, driverNames.length);
        } else {
          syncedNames = sessionFilterNames;
        }

        await _setFilterWheelNames(syncedNames);
        logger.debug(
          'Session filter names synced: $syncedNames',
          source: 'DeviceService',
        );
        return;
      }

      // Priority 3: Use driver-reported names (already set, no sync needed)
      logger.debug(
        'No profile or session filter names; using driver-reported names',
        source: 'DeviceService',
      );
    } catch (e) {
      // Don't fail connection if filter name sync fails - log the error
      logger.warning(
        'Failed to sync filter names: $e',
        source: 'DeviceService',
      );
    }
  }

  /// After a failed verify, sync position/moving from hardware instead of
  /// blindly clearing moving state while the wheel is still rotating.
  Future<bool> _recoverFilterWheelMovingState(
    String deviceId,
    FilterWheelStateSink filterWheelNotifier,
  ) async {
    try {
      final status = await _backend.getFilterWheelStatus(deviceId);
      filterWheelNotifier.updatePosition(status.position);
      final stillMoving = status.moving || status.position < 0;
      filterWheelNotifier.setMoving(stillMoving);
      return stillMoving;
    } on Object catch (e) {
      _ports.log(
        (logger) => logger.warning(
          'Filter wheel moving-state recovery failed for $deviceId: $e',
          source: 'DeviceService',
        ),
      );
      return false;
    }
  }

  Future<void> _verifyFilterWheelPosition({
    required String deviceId,
    required int expectedPosition,
    required List<String> filterNames,
    required int generation,
  }) async {
    final deadline = DateTime.now().add(_verifyTimeout);
    final filterWheelNotifier = _ports.filterWheelSink;

    while (true) {
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Filter wheel verification was canceled.');
      }

      final status = await _backend.getFilterWheelStatus(deviceId);
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Filter wheel verification was canceled.');
      }
      final isMoving = status.moving || status.position < 0;

      filterWheelNotifier.updatePosition(status.position);
      filterWheelNotifier.setMoving(isMoving);

      if (!isMoving && status.position == expectedPosition) {
        return;
      }

      if (!isMoving && status.position != expectedPosition) {
        final expectedName = _formatFilterName(filterNames, expectedPosition);
        final actualName = _formatFilterName(filterNames, status.position);
        throw Exception(
          'Filter wheel reported "$actualName" after change, expected "$expectedName".',
        );
      }

      if (DateTime.now().isAfter(deadline)) {
        final expectedName = _formatFilterName(filterNames, expectedPosition);
        final lastName = _formatFilterName(filterNames, status.position);
        throw Exception(
          'Filter wheel did not reach "$expectedName" within ${_verifyTimeout.inSeconds}s '
          '(last reported "$lastName").',
        );
      }

      await Future.delayed(_verifyPollInterval);
    }
  }

  String _formatFilterName(List<String> filterNames, int position) {
    if (position >= 0 && position < filterNames.length) {
      return filterNames[position];
    }
    return 'Position $position';
  }
}
