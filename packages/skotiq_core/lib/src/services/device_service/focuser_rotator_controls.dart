part of '../device_service.dart';

extension _DeviceServiceFocuserRotatorControls on DeviceService {
  /// Get the connected camera device ID.
  ///
  /// An equipment profile is connection intent, not live command authority.
  /// Falling back to it while disconnected can send an autofocus command to a
  /// stale device on the current backend.
  Future<String?> _getCameraDeviceId() async =>
      _connectedDeviceIdFor(DeviceType.camera);

  /// Get the connected focuser device ID. Active-profile IDs are deliberately
  /// not used here; only the connected state has authority to move hardware.
  Future<String?> _getFocuserDeviceId() async =>
      _connectedDeviceIdFor(DeviceType.focuser);

  bool _isStillConnectedToFocuser(String deviceId) =>
      _isStillConnectedTo(DeviceType.focuser, deviceId);

  void _validateFocuserMoveAdmission({bool requireAbsolute = false}) {
    final state = _ref.read(focuserStateProvider);
    if (state.connectionState != DeviceConnectionState.connected ||
        state.deviceId == null ||
        state.deviceId!.isEmpty) {
      throw Exception('No focuser connected');
    }
    if (_isAutofocusRunning) {
      throw StateError(
        'Cannot move the focuser manually while autofocus is running.',
      );
    }
    if (_isFocuserMoveRunning || state.isMoving) {
      throw StateError('Another focuser move is already in progress.');
    }
    if (requireAbsolute && !state.isAbsolute) {
      throw UnsupportedError(
        'This focuser does not support absolute positioning.',
      );
    }
  }

  Future<bool> _recoverFocuserMovingState(String deviceId) async {
    if (!_isStillConnectedToFocuser(deviceId)) return false;
    final notifier = _ref.read(focuserStateProvider.notifier);
    try {
      final status = await _backend.getFocuserStatus(deviceId);
      if (!_isStillConnectedToFocuser(deviceId)) return false;
      notifier.updatePosition(status.position);
      notifier.setMoving(status.moving);
      if (status.temperature != null) {
        notifier.updateTemperature(status.temperature!);
      }
      return status.moving;
    } catch (e) {
      // The focuser move already failed; this is the follow-up status read that
      // decides whether the hardware is still travelling. If that read also
      // fails we cannot know, so we report "not moving" and clear the spinner —
      // but the operator must see that the state is assumed, not measured.
      logSafely(
        _ref,
        (l) => l.warning(
          'Could not read focuser $deviceId status after a failed move; '
          'assuming it is stopped (moving state may be stale): $e',
          source: 'DeviceService',
        ),
      );
      return false;
    }
  }

  Future<void> _moveFocuserTo(int position) async {
    if (position < 0) {
      throw ArgumentError.value(position, 'position', 'Must be non-negative');
    }
    _validateFocuserMoveAdmission(requireAbsolute: true);
    final initialState = _ref.read(focuserStateProvider);
    final maxPosition = initialState.maxPosition;
    if (maxPosition != null && maxPosition > 0 && position > maxPosition) {
      throw RangeError.range(position, 0, maxPosition, 'position');
    }

    _isFocuserMoveRunning = true;
    final deviceId = await _getFocuserDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isFocuserMoveRunning = false;
      throw Exception('No focuser connected');
    }

    final focuserNotifier = _ref.read(focuserStateProvider.notifier);
    final operationsNotifier = _ref.read(activeOperationsProvider.notifier);

    focuserNotifier.setMoving(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.focuserMove,
      description: 'Moving focuser to $position',
    );

    var commandWasSent = false;
    var hardwareStillMoving = false;
    try {
      if (!_isStillConnectedToFocuser(deviceId)) {
        throw StateError('Focuser connection changed; move was not sent.');
      }
      final verifyGeneration = ++_focuserVerifyGeneration;
      await _backend.focuserMoveTo(deviceId, position);
      commandWasSent = true;
      await _verifyFocuserPosition(
        deviceId: deviceId,
        targetPosition: position,
        generation: verifyGeneration,
      );
    } catch (e) {
      logSafely(
        _ref,
        (l) => l.error(
          'Focuser $deviceId absolute move to $position failed '
          '(command sent: $commandWasSent): $e',
          source: 'DeviceService',
        ),
      );
      if (commandWasSent) {
        hardwareStillMoving = await _recoverFocuserMovingState(deviceId);
      }
      rethrow;
    } finally {
      _isFocuserMoveRunning = false;
      if (!hardwareStillMoving) {
        focuserNotifier.setMoving(false);
      }
      operationsNotifier.completeOperation(
        OperationType.focuserMove,
        operationId: operationId,
      );
    }
  }

  /// Move focuser by relative amount
  /// Uses the backend's native relative move which queries actual device position
  Future<void> _moveFocuserRelative(int delta) async {
    if (delta == 0) {
      throw ArgumentError.value(delta, 'delta', 'Must not be zero');
    }
    _validateFocuserMoveAdmission();
    _isFocuserMoveRunning = true;
    final deviceId = await _getFocuserDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isFocuserMoveRunning = false;
      throw Exception('No focuser connected');
    }

    final focuserNotifier = _ref.read(focuserStateProvider.notifier);
    final operationsNotifier = _ref.read(activeOperationsProvider.notifier);

    focuserNotifier.setMoving(true);
    final direction = delta > 0 ? 'out' : 'in';
    final operationId = operationsNotifier.startOperation(
      type: OperationType.focuserMove,
      description: 'Moving focuser ${delta.abs()} steps $direction',
    );

    var commandWasSent = false;
    var hardwareStillMoving = false;
    try {
      final currentStatus = await _backend.getFocuserStatus(deviceId);
      if (!_isStillConnectedToFocuser(deviceId)) {
        throw StateError('Focuser connection changed; move was not sent.');
      }
      if (!currentStatus.connected) {
        throw StateError('Focuser disconnected before the move was sent.');
      }
      if (currentStatus.moving) {
        throw StateError('The focuser is already moving.');
      }
      final targetPosition = currentStatus.position + delta;
      if (targetPosition < 0) {
        throw RangeError.value(
          targetPosition,
          'targetPosition',
          'Relative move would pass position 0',
        );
      }
      final maxPosition = currentStatus.maxPosition;
      if (maxPosition != null &&
          maxPosition > 0 &&
          targetPosition > maxPosition) {
        throw RangeError.range(
          targetPosition,
          0,
          maxPosition,
          'targetPosition',
        );
      }

      FocuserCapabilities? capabilities;
      try {
        capabilities = await _backend.getFocuserCapabilities(deviceId);
      } catch (e) {
        // Capability lookup is advisory. The status and command endpoints
        // remain authoritative for drivers that do not expose capabilities.
        // Logged because losing it also loses the maxIncrement clamp below.
        logSafely(
          _ref,
          (l) => l.info(
            'Focuser $deviceId capability lookup failed; proceeding without '
            'the driver maxIncrement clamp: $e',
            source: 'DeviceService',
          ),
        );
      }
      if (!_isStillConnectedToFocuser(deviceId)) {
        throw StateError('Focuser connection changed; move was not sent.');
      }
      final maxIncrement = capabilities?.maxIncrement ?? 0;
      if (maxIncrement > 0 && delta.abs() > maxIncrement) {
        throw RangeError.range(
          delta.abs(),
          1,
          maxIncrement,
          'delta',
          'Relative move exceeds the driver maximum increment',
        );
      }

      // Use backend's native relative move which queries actual device position
      final verifyGeneration = ++_focuserVerifyGeneration;
      await _backend.focuserMoveRelative(deviceId, delta);
      commandWasSent = true;
      await _verifyFocuserPosition(
        deviceId: deviceId,
        targetPosition: targetPosition,
        generation: verifyGeneration,
      );
    } catch (e) {
      logSafely(
        _ref,
        (l) => l.error(
          'Focuser $deviceId relative move of $delta steps failed '
          '(command sent: $commandWasSent): $e',
          source: 'DeviceService',
        ),
      );
      if (commandWasSent) {
        hardwareStillMoving = await _recoverFocuserMovingState(deviceId);
      }
      rethrow;
    } finally {
      _isFocuserMoveRunning = false;
      if (!hardwareStillMoving) {
        focuserNotifier.setMoving(false);
      }
      operationsNotifier.completeOperation(
        OperationType.focuserMove,
        operationId: operationId,
      );
    }
  }

  Future<void> _haltFocuser() async {
    final deviceId = await _getFocuserDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No focuser connected');
    }

    final focuserNotifier = _ref.read(focuserStateProvider.notifier);
    _focuserVerifyGeneration++;

    try {
      if (!_isStillConnectedToFocuser(deviceId)) {
        throw StateError('Focuser connection changed; halt was not sent.');
      }
      await _backend.focuserHalt(deviceId);
      // Query actual position from device after halt
      final status = await _backend.getFocuserStatus(deviceId);
      focuserNotifier.updatePosition(status.position);
    } finally {
      focuserNotifier.setMoving(false);
    }
  }
}
