import 'dart:async';

import '../../backend/skotiq_backend.dart';
import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/imaging/imaging_models.dart' show AutofocusSettings;
import '../../models/notification/notification_categories.dart'
    show NotificationCategory;
import '../../models/operation_type.dart';
import 'device_ports.dart';

/// How often a focuser that reads as moving is re-read from the device, and
/// for how long, when the move that started it never reports its end.
const Duration _settleInterval = Duration(seconds: 3);
const Duration _settleLimit = Duration(minutes: 10);

/// The focuser's commands (absolute and relative moves, halt) and the moves
/// a filter's focus offset makes, each verified against the focuser's own
/// status. Manual moves are exclusive across every UI surface.
class FocuserController {
  FocuserController({
    required SkotiqBackend backend,
    required FocuserPorts ports,
    required bool Function() isAutofocusRunning,
    required DeviceNotice tell,
  }) : _backend = backend,
       _ports = ports,
       _isAutofocusRunning = isAutofocusRunning,
       _tell = tell;

  final SkotiqBackend _backend;
  final FocuserPorts _ports;
  final bool Function() _isAutofocusRunning;
  final DeviceNotice _tell;

  static const Duration _moveTimeout = Duration(seconds: 300);
  static const Duration _movePollInterval = Duration(milliseconds: 500);
  static const Duration _stallSettle = Duration(seconds: 2);

  /// A widget's local busy flag cannot stop a dashboard button and an
  /// equipment dialog from driving the same focuser at the same time.
  bool _isMoveRunning = false;

  /// Whether a move this controller drives is in flight.
  bool get isMoveRunning => _isMoveRunning;

  /// Bumped to retire the position verify in flight.
  int _verifyGeneration = 0;

  /// Re-reads the focuser while a move it did not command reads as moving.
  Timer? _settleWatch;

  /// The last focus offset applied per filter wheel, so several wheels do not
  /// clobber each other's delta.
  final Map<String, int> _lastAppliedFilterOffsetByWheel = {};

  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _settleWatch?.cancel();
    _settleWatch = null;
  }

  /// Stop verifying the move in flight: the focuser went away or the
  /// connection changed.
  void cancelVerify() => _verifyGeneration++;

  Future<void> moveTo(int position) => _moveFocuserTo(position);

  Future<void> moveRelative(int delta) => _moveFocuserRelative(delta);

  Future<void> halt() => _haltFocuser();

  /// Follow a move started elsewhere until the focuser says it stopped.
  void watchMoveSettle() => _watchFocuserMoveSettle();

  /// The move [watchMoveSettle] follows reported its end.
  void stopMoveSettleWatch() {
    _settleWatch?.cancel();
    _settleWatch = null;
  }

  /// Move the focuser by [filterName]'s focus offset after a filter change.
  Future<void> applyFilterOffset(
    String filterName, {
    bool rethrowOnFailure = false,
  }) => _applyFilterFocusOffset(filterName, rethrowOnFailure: rethrowOnFailure);

  /// The wheel [wheelId] connected holding [filterName]: the focuser already
  /// embodies that filter's offset, so the next change measures from it.
  void seedWheelOffset(String wheelId, String filterName) =>
      _lastAppliedFilterOffsetByWheel[wheelId] = _resolveConfiguredFilterOffset(
        filterName,
      );

  void forgetWheelOffset(String wheelId) =>
      _lastAppliedFilterOffsetByWheel.remove(wheelId);

  void clearWheelOffsets() => _lastAppliedFilterOffsetByWheel.clear();

  /// A move started elsewhere (the sequencer, an autofocus run, the host) has
  /// no end event when it fails. While the focuser reads as moving, its status
  /// is the authority: once the device says it has stopped, so does the app.
  void _watchFocuserMoveSettle() {
    _settleWatch?.cancel();
    final deadline = DateTime.now().add(_settleLimit);
    var inFlight = false;
    _settleWatch = Timer.periodic(_settleInterval, (timer) async {
      final state = _ports.focuser;
      final deviceId = state.deviceId;
      if (_disposed ||
          !state.isMoving ||
          deviceId == null ||
          DateTime.now().isAfter(deadline)) {
        timer.cancel();
        return;
      }
      // A move this service drives settles the state itself.
      if (inFlight || _isMoveRunning) return;
      inFlight = true;
      try {
        final status = await _backend.getFocuserStatus(deviceId);
        if (_disposed || !timer.isActive) return;
        if (_ports.focuser.deviceId != deviceId) return;
        if (!status.moving) {
          final notifier = _ports.focuserSink;
          notifier.updatePosition(status.position);
          notifier.setMoving(false);
          timer.cancel();
        }
      } catch (_) {
        // An unreadable focuser keeps its last state; the next tick retries.
      } finally {
        inFlight = false;
      }
    });
  }

  /// The connected focuser's id. Active-profile ids are deliberately not
  /// used here; only the connected state has authority to move hardware.
  Future<String?> _getFocuserDeviceId() async =>
      _ports.connectedDeviceId(DeviceType.focuser);

  bool _isStillConnectedToFocuser(String deviceId) =>
      _ports.isStillConnectedTo(DeviceType.focuser, deviceId);

  void _validateFocuserMoveAdmission({bool requireAbsolute = false}) {
    final state = _ports.focuser;
    if (state.connectionState != DeviceConnectionState.connected ||
        state.deviceId == null ||
        state.deviceId!.isEmpty) {
      throw Exception('No focuser connected');
    }
    if (_isAutofocusRunning()) {
      throw StateError(
        'Cannot move the focuser manually while autofocus is running.',
      );
    }
    if (_isMoveRunning || state.isMoving) {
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
    final notifier = _ports.focuserSink;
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
      _ports.log(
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
    final initialState = _ports.focuser;
    final maxPosition = initialState.maxPosition;
    if (maxPosition != null && maxPosition > 0 && position > maxPosition) {
      throw RangeError.range(position, 0, maxPosition, 'position');
    }

    _isMoveRunning = true;
    final deviceId = await _getFocuserDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isMoveRunning = false;
      throw Exception('No focuser connected');
    }

    final focuserNotifier = _ports.focuserSink;
    final operationsNotifier = _ports.operations;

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
      final verifyGeneration = ++_verifyGeneration;
      await _backend.focuserMoveTo(deviceId, position);
      commandWasSent = true;
      await _verifyFocuserPosition(
        deviceId: deviceId,
        targetPosition: position,
        generation: verifyGeneration,
      );
    } catch (e) {
      _ports.log(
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
      _isMoveRunning = false;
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
    _isMoveRunning = true;
    final deviceId = await _getFocuserDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      _isMoveRunning = false;
      throw Exception('No focuser connected');
    }

    final focuserNotifier = _ports.focuserSink;
    final operationsNotifier = _ports.operations;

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
        _ports.log(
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
      final verifyGeneration = ++_verifyGeneration;
      await _backend.focuserMoveRelative(deviceId, delta);
      commandWasSent = true;
      await _verifyFocuserPosition(
        deviceId: deviceId,
        targetPosition: targetPosition,
        generation: verifyGeneration,
      );
    } catch (e) {
      _ports.log(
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
      _isMoveRunning = false;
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

    final focuserNotifier = _ports.focuserSink;
    _verifyGeneration++;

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

  /// Verify focuser reached target position with polling and timeout.
  ///
  /// Polls the focuser position every 500ms until it reaches the target
  /// (within 1 step tolerance). Times out after 300 seconds. A focuser that
  /// reads stopped short of the target is a stall only once its position
  /// has held for [_stallSettle]: some drivers report
  /// the stop before their last position read.
  Future<void> _verifyFocuserPosition({
    required String deviceId,
    required int targetPosition,
    required int generation,
  }) async {
    final deadline = DateTime.now().add(_moveTimeout);
    final focuserNotifier = _ports.focuserSink;
    ({int position, DateTime since})? stoppedShort;

    while (true) {
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Focuser verification was canceled.');
      }

      final status = await _backend.getFocuserStatus(deviceId);
      if (_disposed || generation != _verifyGeneration) {
        throw StateError('Focuser verification was canceled.');
      }
      focuserNotifier.updatePosition(status.position);
      focuserNotifier.setMoving(status.moving);
      if (status.temperature != null) {
        focuserNotifier.updateTemperature(status.temperature!);
      }

      if ((status.position - targetPosition).abs() <= 1) {
        focuserNotifier.setMoving(false);
        return;
      }

      if (status.moving) {
        stoppedShort = null;
      } else {
        if (stoppedShort?.position != status.position) {
          stoppedShort = (position: status.position, since: DateTime.now());
        }
        if (DateTime.now().difference(stoppedShort!.since) >= _stallSettle) {
          throw Exception(
            'Focuser stalled at position ${status.position}, '
            'target was $targetPosition.',
          );
        }
      }

      if (DateTime.now().isAfter(deadline)) {
        throw Exception(
          'Focuser did not reach position $targetPosition within '
          '${_moveTimeout.inSeconds}s '
          '(last reported position: ${status.position}).',
        );
      }

      await Future.delayed(_movePollInterval);
    }
  }

  /// Resolve the configured focuser offset (steps) for [filterName].
  ///
  /// Per-filter autofocus config `focusOffset` takes precedence; otherwise
  /// the general filter-offset table applies; 0 when unconfigured. Single
  /// source of truth for both offset application and the connect-time
  /// baseline seed.
  int _resolveConfiguredFilterOffset(String filterName) {
    try {
      final appSettings = _ports.appSettings;
      if (appSettings != null) {
        final afFilterSettings = AutofocusSettings.parseFilterSettingsJson(
          appSettings.afFilterSettingsJson,
        );
        final perFilterConfig = afFilterSettings[filterName];
        if (perFilterConfig != null && perFilterConfig.focusOffset != 0) {
          return perFilterConfig.focusOffset;
        }
      }
      final filterOffsetState = _ports.filterOffsets;
      return filterOffsetState.offsets[filterName] ?? 0;
    } on Object {
      return 0;
    }
  }

  /// Apply focus offset for a given filter
  ///
  /// Checks if there's a configured offset for this filter and moves
  /// the focuser accordingly. This is called automatically by setFilterWheelPosition.
  /// Respects the `useFilterFocusOffsets` toggle from AppSettings.
  ///
  /// Uses delta-based offset application: when switching from filter A to
  /// filter B, the focuser is moved by (B_offset - A_offset) rather than
  /// cumulative addition, preventing drift over multiple filter changes.
  ///
  /// Per-filter autofocus config `focusOffset` values from AppSettings take
  /// precedence over the general filter offset provider values.
  Future<void> _applyFilterFocusOffset(
    String filterName, {
    bool rethrowOnFailure = false,
  }) async {
    try {
      // Check if filter focus offsets are enabled in settings.
      // If settings haven't loaded yet, skip offsets (fail closed) rather than
      // applying offsets the user may have disabled.
      final appSettings = _ports.appSettings;
      if (appSettings == null || !appSettings.useFilterFocusOffsets) {
        final loggingService = _ports.logger;
        loggingService.debug(
          appSettings == null
              ? 'Filter focus offsets skipped: settings not yet loaded for "$filterName"'
              : 'Filter focus offsets disabled in settings, skipping offset for "$filterName"',
          source: 'DeviceService',
        );
        return;
      }

      final focuserDeviceId = await _getFocuserDeviceId();
      if (focuserDeviceId == null || focuserDeviceId.isEmpty) {
        return;
      }

      final focuserState = _ports.focuser;
      if (focuserState.connectionState != DeviceConnectionState.connected) {
        return;
      }

      final newOffset = _resolveConfiguredFilterOffset(filterName);

      final filterWheelDeviceId = _ports.filterWheel.deviceId;
      final offsetKey = filterWheelDeviceId?.isNotEmpty == true
          ? filterWheelDeviceId!
          : '__default_filter_wheel__';
      final lastAppliedOffset = _lastAppliedFilterOffsetByWheel[offsetKey] ?? 0;

      final delta = newOffset - lastAppliedOffset;

      if (delta == 0) {
        // No movement needed
        final loggingService = _ports.logger;
        loggingService.debug(
          'Filter "$filterName" offset ($newOffset) same as previous, no focuser move needed',
          source: 'DeviceService',
        );
        return;
      }

      if (_isMoveRunning || (focuserState.isMoving && !_isAutofocusRunning())) {
        throw StateError(
          'Cannot apply the filter focus offset while another focuser move '
          'is in progress.',
        );
      }

      // Move focuser by the delta amount. Unknown position is not a safe zero:
      // fabricating it can drive an absolute focuser hard into its inward stop.
      final currentPosition = focuserState.position;
      if (currentPosition == null) {
        throw StateError(
          'Cannot apply filter focus offset: focuser position is unknown.',
        );
      }
      final targetPosition = currentPosition + delta;
      if (targetPosition < 0 ||
          (focuserState.maxPosition != null &&
              focuserState.maxPosition! > 0 &&
              targetPosition > focuserState.maxPosition!)) {
        throw RangeError(
          'Filter focus offset would move the focuser outside its reported '
          'travel range (target $targetPosition).',
        );
      }

      final focuserNotifier = _ports.focuserSink;
      _isMoveRunning = true;
      focuserNotifier.setMoving(true);

      var commandWasSent = false;
      var hardwareStillMoving = false;
      // Temperature compensation does not judge this move, and afterwards
      // measures from the shifted position: an offset is not a new focus.
      final compensation = _ports.offsetMoves;
      var offsetApplied = 0;
      compensation.beginOffsetMove();
      try {
        if (!_isStillConnectedToFocuser(focuserDeviceId)) {
          throw StateError(
            'Focuser connection changed before the filter offset was sent.',
          );
        }
        final verifyGeneration = ++_verifyGeneration;
        if (focuserState.isAbsolute) {
          await _backend.focuserMoveTo(focuserDeviceId, targetPosition);
        } else {
          await _backend.focuserMoveRelative(focuserDeviceId, delta);
        }
        commandWasSent = true;
        // Verify the focuser reached the target before recording the offset
        // as applied. Recording on send poisons the delta bookkeeping after a
        // stalled move: every later filter change computes its delta from an
        // offset that was never physically applied, walking focus off across
        // the night with no error anywhere.
        await _verifyFocuserPosition(
          deviceId: focuserDeviceId,
          targetPosition: targetPosition,
          generation: verifyGeneration,
        );
        _lastAppliedFilterOffsetByWheel[offsetKey] = newOffset;
        offsetApplied = delta;

        final loggingService = _ports.logger;
        loggingService.info(
          'Applied focus offset for filter "$filterName": delta=$delta steps '
          '(offset=$newOffset, moved to position $targetPosition)',
          source: 'DeviceService',
        );
      } catch (_) {
        if (commandWasSent) {
          hardwareStillMoving = await _recoverFocuserMovingState(
            focuserDeviceId,
          );
        }
        rethrow;
      } finally {
        compensation.endOffsetMove(appliedSteps: offsetApplied);
        _isMoveRunning = false;
        if (!hardwareStillMoving) {
          focuserNotifier.setMoving(false);
        }
      }
    } catch (e) {
      // Don't fail filter change if focus offset fails — but surface it
      // beyond the log: frames will be soft on this filter until the user
      // intervenes, which is worth a toast, not just a log line.
      final loggingService = _ports.logger;
      loggingService.error(
        'Failed to apply focus offset for filter "$filterName": $e',
        source: 'DeviceService',
      );
      try {
        _tell(
          NotificationCategory.focusOffsetFailed,
          title: 'Filter Focus Offset Failed',
          body:
              'Focus offset for filter "$filterName" failed: $e. Frames may '
              'be out of focus until the focuser is checked.',
          severity: EventSeverity.warning,
        );
      } on Object {
        // The router is unavailable while the app tears down; the log entry
        // above remains the record.
      }
      if (rethrowOnFailure) {
        rethrow;
      }
    }
  }
}
