import '../../backend/skotiq_backend.dart';
import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/operation_type.dart';
import 'device_ports.dart';

/// The rotator's commands: move, halt, reverse and sky-PA sync, each verified
/// against the rotator's own status.
class RotatorController {
  RotatorController({
    required SkotiqBackend backend,
    required RotatorPorts ports,
  }) : _backend = backend,
       _ports = ports;

  final SkotiqBackend _backend;
  final RotatorPorts _ports;

  bool _isCommandRunning = false;

  /// Bumped to retire the position verify in flight.
  int _verifyGeneration = 0;

  bool _disposed = false;

  void dispose() => _disposed = true;

  /// Stop verifying the move in flight: the rotator went away or the
  /// connection changed.
  void cancelVerify() => _verifyGeneration++;

  /// The connected rotator's id. Active-profile ids are deliberately
  /// excluded because they describe intended equipment, not a live connection.
  Future<String?> _getDeviceId() async =>
      _ports.connectedDeviceId(DeviceType.rotator);

  bool _isStillConnectedTo(String deviceId) =>
      _ports.isStillConnectedTo(DeviceType.rotator, deviceId);

  Future<RotatorCapabilities?> _getCapabilities(String deviceId) async {
    try {
      return await _backend.getRotatorCapabilities(deviceId);
    } catch (e) {
      // Null means "capabilities unknown"; every caller then skips its
      // canReverse/canMoveAbsolute/canSync guard and lets the driver reject
      // the command instead. Log it so an unexpected permissive path is
      // traceable rather than looking like the driver advertised support.
      _ports.log(
        (l) => l.info(
          'Rotator $deviceId capability lookup failed; capability guards will '
          'be skipped and the driver becomes the authority: $e',
          source: 'DeviceService',
        ),
      );
      return null;
    }
  }

  void _validateCommandAdmission() {
    final state = _ports.rotator;
    if (state.connectionState != DeviceConnectionState.connected ||
        state.deviceId == null ||
        state.deviceId!.isEmpty) {
      throw Exception('No rotator connected');
    }
    if (_isCommandRunning || state.isMoving) {
      throw StateError('Another rotator command is already in progress.');
    }
  }

  Future<bool> _recoverMovingState(String deviceId) async {
    if (!_isStillConnectedTo(deviceId)) return false;
    final notifier = _ports.rotatorSink;
    try {
      final status = await _backend.getRotatorStatus(deviceId);
      if (!_isStillConnectedTo(deviceId)) return false;
      notifier.updatePosition(
        status.position,
        mechanicalPosition: status.mechanicalPosition,
      );
      final moving = status.moving || status.isMoving;
      notifier.setMoving(moving);
      return moving;
    } catch (e) {
      // Same shape as the focuser recovery read: the move already failed and
      // this status read is what decides whether the rotator is still turning.
      // Failing it means we clear the spinner on an assumption, not a reading.
      _ports.log(
        (l) => l.warning(
          'Could not read rotator $deviceId status after a failed move; '
          'assuming it is stopped (moving state may be stale): $e',
          source: 'DeviceService',
        ),
      );
      return false;
    }
  }

  /// Write the rotator's reverse-direction flag to the driver, then mirror
  /// it into local state so the equipment card reflects the new setting.
  Future<void> setReversed(bool reversed) async {
    _validateCommandAdmission();
    _isCommandRunning = true;
    final deviceId = await _getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isCommandRunning = false;
      throw Exception('No rotator connected');
    }
    try {
      final capabilities = await _getCapabilities(deviceId);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError(
          'Rotator connection changed; reverse was not written.',
        );
      }
      if (capabilities != null && !capabilities.canReverse) {
        throw UnsupportedError(
          'This rotator does not support reversing direction.',
        );
      }
      await _backend.rotatorSetReverse(deviceId, reversed);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed after reverse was set.');
      }
      _ports.rotatorSink.setReversed(reversed);
    } finally {
      _isCommandRunning = false;
    }
  }

  /// Move rotator to an absolute angle (0-360 degrees).
  Future<void> moveTo(double angle) async {
    if (!angle.isFinite) {
      throw ArgumentError.value(angle, 'angle', 'Must be finite');
    }
    _validateCommandAdmission();
    _isCommandRunning = true;
    final deviceId = await _getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isCommandRunning = false;
      throw Exception('No rotator connected');
    }

    final rotatorNotifier = _ports.rotatorSink;
    final operationsNotifier = _ports.operations;

    rotatorNotifier.setMoving(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.rotatorMove,
      description: 'Moving rotator to ${angle.toStringAsFixed(1)}°',
    );

    var commandWasSent = false;
    var hardwareStillMoving = false;
    try {
      final capabilities = await _getCapabilities(deviceId);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed; move was not sent.');
      }
      if (capabilities != null && !capabilities.canMoveAbsolute) {
        throw UnsupportedError(
          'This rotator does not support absolute positioning.',
        );
      }
      final min = capabilities?.minAngleDeg;
      final max = capabilities?.maxAngleDeg;
      final hasDriverRange =
          min != null &&
          max != null &&
          min.isFinite &&
          max.isFinite &&
          min < max;
      final lower = hasDriverRange ? min : 0.0;
      final upper = hasDriverRange ? max : 360.0;
      if (angle < lower || angle > upper) {
        throw RangeError.value(
          angle,
          'angle',
          'Must be between $lower and $upper degrees',
        );
      }

      final verifyGeneration = ++_verifyGeneration;
      await _backend.rotatorMoveTo(deviceId, angle);
      commandWasSent = true;
      // Poll until movement completes
      await _verifyPosition(
        deviceId: deviceId,
        targetAngle: angle,
        generation: verifyGeneration,
      );
    } catch (e) {
      _ports.log(
        (l) => l.error(
          'Rotator $deviceId absolute move to ${angle.toStringAsFixed(1)}° '
          'failed (command sent: $commandWasSent): $e',
          source: 'DeviceService',
        ),
      );
      if (commandWasSent) {
        hardwareStillMoving = await _recoverMovingState(deviceId);
      }
      rethrow;
    } finally {
      _isCommandRunning = false;
      if (!hardwareStillMoving) {
        rotatorNotifier.setMoving(false);
      }
      operationsNotifier.completeOperation(
        OperationType.rotatorMove,
        operationId: operationId,
      );
    }
  }

  /// Move rotator by a relative angle (degrees).
  Future<void> moveRelative(double delta) async {
    if (!delta.isFinite || delta == 0) {
      throw ArgumentError.value(delta, 'delta', 'Must be finite and non-zero');
    }
    _validateCommandAdmission();
    _isCommandRunning = true;
    final deviceId = await _getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isCommandRunning = false;
      throw Exception('No rotator connected');
    }

    final rotatorNotifier = _ports.rotatorSink;
    final operationsNotifier = _ports.operations;

    final direction = delta > 0 ? 'CW' : 'CCW';
    rotatorNotifier.setMoving(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.rotatorMove,
      description: 'Rotating ${delta.abs().toStringAsFixed(1)}° $direction',
    );

    var commandWasSent = false;
    var hardwareStillMoving = false;
    try {
      final currentStatus = await _backend.getRotatorStatus(deviceId);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed; move was not sent.');
      }
      if (!currentStatus.connected) {
        throw StateError('Rotator disconnected before the move was sent.');
      }
      if (currentStatus.moving || currentStatus.isMoving) {
        throw StateError('The rotator is already moving.');
      }
      final currentAngle = currentStatus.position;
      final targetAngle = (currentAngle + delta) % 360.0;

      final verifyGeneration = ++_verifyGeneration;
      await _backend.rotatorMoveRelative(deviceId, delta);
      commandWasSent = true;
      await _verifyPosition(
        deviceId: deviceId,
        targetAngle: targetAngle,
        generation: verifyGeneration,
      );
    } catch (e) {
      _ports.log(
        (l) => l.error(
          'Rotator $deviceId relative move of ${delta.toStringAsFixed(1)}° '
          'failed (command sent: $commandWasSent): $e',
          source: 'DeviceService',
        ),
      );
      if (commandWasSent) {
        hardwareStillMoving = await _recoverMovingState(deviceId);
      }
      rethrow;
    } finally {
      _isCommandRunning = false;
      if (!hardwareStillMoving) {
        rotatorNotifier.setMoving(false);
      }
      operationsNotifier.completeOperation(
        OperationType.rotatorMove,
        operationId: operationId,
      );
    }
  }

  Future<void> halt() async {
    final deviceId = await _getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No rotator connected');
    }

    final rotatorNotifier = _ports.rotatorSink;
    _verifyGeneration++;

    try {
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed; halt was not sent.');
      }
      await _backend.rotatorHalt(deviceId);
      // Query actual angle from device after halt
      final angle = await _backend.rotatorGetAngle(deviceId);
      rotatorNotifier.updatePosition(angle);
    } finally {
      rotatorNotifier.setMoving(false);
    }
  }

  Future<void> syncToPa(double positionAngle) async {
    if (!positionAngle.isFinite || positionAngle < 0 || positionAngle > 360) {
      throw RangeError.range(positionAngle, 0, 360, 'positionAngle');
    }
    _validateCommandAdmission();
    _isCommandRunning = true;
    final deviceId = await _getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isCommandRunning = false;
      throw Exception('No rotator connected');
    }

    try {
      final capabilities = await _getCapabilities(deviceId);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed; sync was not sent.');
      }
      if (capabilities != null && !capabilities.canSync) {
        throw UnsupportedError('This rotator does not support sky-PA sync.');
      }
      await _backend.rotatorSyncToPa(deviceId, positionAngle);
      final status = await _backend.getRotatorStatus(deviceId);
      if (!_isStillConnectedTo(deviceId)) {
        throw StateError('Rotator connection changed after sync.');
      }
      _ports.rotatorSink.updatePosition(
        status.position,
        mechanicalPosition: status.mechanicalPosition,
      );
    } finally {
      _isCommandRunning = false;
    }
  }

  /// Verify rotator reached target angle with polling and timeout.
  ///
  /// Polls the rotator angle every 500ms until it reaches the target
  /// (within 0.5 degree tolerance). Times out after 120 seconds.
  static const Duration _moveTimeout = Duration(seconds: 120);
  static const Duration _movePollInterval = Duration(milliseconds: 500);

  Future<void> _verifyPosition({
    required String deviceId,
    required double targetAngle,
    required int generation,
  }) async {
    final deadline = DateTime.now().add(_moveTimeout);
    final rotatorNotifier = _ports.rotatorSink;

    while (true) {
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Rotator verification was canceled.');
      }

      final status = await _backend.getRotatorStatus(deviceId);
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Rotator verification was canceled.');
      }
      rotatorNotifier.updatePosition(
        status.position,
        mechanicalPosition: status.mechanicalPosition,
      );
      rotatorNotifier.setMoving(status.moving);

      // Check if we're within tolerance (handle wraparound at 0/360)
      final diff = (status.position - targetAngle).abs();
      final wrappedDiff = (360.0 - diff).abs();
      final effectiveDiff = diff < wrappedDiff ? diff : wrappedDiff;

      if (effectiveDiff < 0.5) {
        rotatorNotifier.setMoving(false);
        return;
      }

      // Check if rotator stopped moving but hasn't reached target (stall)
      if (!status.moving && effectiveDiff >= 0.5) {
        throw Exception(
          'Rotator stalled at ${status.position.toStringAsFixed(1)}°, '
          'target was ${targetAngle.toStringAsFixed(1)}° '
          '(diff: ${effectiveDiff.toStringAsFixed(1)}°).',
        );
      }

      if (DateTime.now().isAfter(deadline)) {
        throw Exception(
          'Rotator did not reach ${targetAngle.toStringAsFixed(1)}° within '
          '${_moveTimeout.inSeconds}s '
          '(last reported angle: ${status.position.toStringAsFixed(1)}°).',
        );
      }

      await Future.delayed(_movePollInterval);
    }
  }
}
