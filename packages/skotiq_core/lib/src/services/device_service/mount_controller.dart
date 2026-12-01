import 'package:skotiq_astro/format.dart';

import '../../backend/skotiq_backend.dart';
import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/equipment/guider_for_move.dart';
import '../../models/operation_type.dart';
import '../mount_home_watcher.dart';
import '../mount_slew_watcher.dart';
import 'device_ports.dart';

/// The mount's commands: GoTo, sync, park, tracking, home, pulse guide.
class MountController {
  MountController({required SkotiqBackend backend, required MountPorts ports})
    : _backend = backend,
      _ports = ports;

  final SkotiqBackend _backend;
  final MountPorts _ports;

  /// Why a slew command fails when the backend is swapped while it waits.
  static const String slewWatchReleasedMessage =
      'Stopped following the slew because the connection to the mount '
      'changed. The mount may still be moving.';

  /// Bumped by Abort slew and by a backend swap; a slew watch started under an
  /// older value stops watching.
  int _slewWatchGeneration = 0;

  /// Why the controller stopped watching a slew it did not abort, or null
  /// when Abort slew ended it.
  String? _slewWatchReleasedReason;

  bool _disposed = false;

  void dispose() => _disposed = true;

  /// Stop watching a slew in flight; its command fails with
  /// [slewWatchReleasedMessage].
  void releaseSlewWatch() {
    _slewWatchReleasedReason = slewWatchReleasedMessage;
    _slewWatchGeneration++;
  }

  Future<String?> _getMountDeviceId() async {
    final mountState = _ports.mount;
    if (mountState.connectionState == DeviceConnectionState.connected &&
        mountState.deviceId != null &&
        mountState.deviceId!.isNotEmpty) {
      return mountState.deviceId;
    }
    // An active profile names the mount the user intends to connect; it does
    // not prove that device is live on the current backend.
    return null;
  }

  /// Tells the operator when a [move] went ahead with the guider silent. A
  /// guider that answered ends the operator's consent to move without it.
  void _noteGuiderForMove(GuiderForMove guider, String move) {
    final notice = guider.noticeFor(move);
    if (notice == null) {
      _ports.guiderSilentMoveAccepted = false;
      return;
    }
    _ports.logger.warning(notice, source: 'DeviceService');
    _ports.warnOperator(title: 'Guider', message: notice);
  }

  /// Slew the mount to J2000 coordinates and wait until it is there.
  ///
  /// The backend call returns once the driver has accepted the slew, not when
  /// the mount arrives, so completion is decided by [MountSlewWatcher] from the
  /// mount's own status. While it watches, the slew progress and the slew
  /// operation's step say how far the mount still has to go.
  Future<void> slewToCoordinates(
    double ra,
    double dec, {
    required bool guiderSilentOk,
  }) async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    final mountNotifier = _ports.mountSink;
    final operationsNotifier = _ports.operations;
    final setProgress = _ports.slewProgress;
    _slewWatchReleasedReason = null;
    final generation = ++_slewWatchGeneration;

    mountNotifier.setSlewing(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.slewToTarget,
      description:
          'Slewing to RA '
          '${CoordinateFormat.raCompact(ra)}, '
          'Dec ${CoordinateFormat.decCompact(dec)}',
      canCancel: true,
    );

    try {
      _noteGuiderForMove(
        await _backend.mountSlewToCoordinates(
          deviceId,
          ra,
          dec,
          guiderSilentOk: guiderSilentOk || _ports.guiderSilentMoveAccepted,
        ),
        'GoTo',
      );
      mountNotifier.setParked(false);
      final watcher = _ports.slewWatchers(
        readStatus: () => _backend.getMountStatus(deviceId),
        targetRa: ra,
        targetDec: dec,
        isCancelled: () =>
            _disposed ||
            generation != _slewWatchGeneration ||
            _ports.mount.deviceId != deviceId,
        onProgress: (progress) {
          if (_disposed || generation != _slewWatchGeneration) return;
          setProgress(progress);
          operationsNotifier.updateProgress(
            OperationType.slewToTarget,
            progress: progress.fraction,
            currentStep:
                'Slewing, ${formatSlewDistance(progress.remainingDegrees)} '
                'to go',
            operationId: operationId,
          );
        },
      );
      final MountStatus arrived;
      try {
        arrived = await watcher.watch();
      } on MountSlewException {
        final released = _slewWatchReleasedReason;
        if (generation != _slewWatchGeneration && released != null) {
          throw MountSlewException(released);
        }
        rethrow;
      }
      mountNotifier.updatePosition(
        arrived.rightAscension,
        arrived.declination,
        arrived.altitude,
        arrived.azimuth,
      );
    } finally {
      if (!_disposed && generation == _slewWatchGeneration) {
        mountNotifier.setSlewing(false);
        setProgress(null);
      }
      operationsNotifier.completeOperation(
        OperationType.slewToTarget,
        operationId: operationId,
      );
    }
  }

  Future<void> syncToCoordinates(double ra, double dec) async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    await _backend.mountSync(deviceId, ra, dec);

    _ports.mountSink.updatePosition(ra, dec, 0.0, 0.0);
  }

  Future<void> park() async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    final mountNotifier = _ports.mountSink;
    final operationsNotifier = _ports.operations;

    mountNotifier.setSlewing(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.parkMount,
      description: 'Parking mount',
    );

    try {
      _noteGuiderForMove(await _backend.mountPark(deviceId), 'park');
      mountNotifier.setParked(true);
      mountNotifier.setTracking(false);
    } finally {
      mountNotifier.setSlewing(false);
      operationsNotifier.completeOperation(
        OperationType.parkMount,
        operationId: operationId,
      );
    }
  }

  Future<void> unpark() async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    final operationsNotifier = _ports.operations;
    final operationId = operationsNotifier.startOperation(
      type: OperationType.unparkMount,
      description: 'Unparking mount',
    );

    try {
      await _backend.mountUnpark(deviceId);
      _ports.mountSink.setParked(false);
    } finally {
      operationsNotifier.completeOperation(
        OperationType.unparkMount,
        operationId: operationId,
      );
    }
  }

  Future<void> setTracking(bool enabled) async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    await _backend.mountSetTracking(deviceId, enabled);
    _ports.mountSink.setTracking(enabled);
  }

  Future<void> setTrackingRate(int rate) async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    await _backend.mountSetTrackingRate(deviceId, rate);
    _ports.mountSink.setTrackingRate(TrackingRate.values[rate]);
  }

  /// Abort mount slew (emergency stop).
  Future<void> abortSlew() async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    final mountNotifier = _ports.mountSink;
    // Ends a home in progress too: the home watcher reads this flag and stops
    // waiting for a mount the operator has just stopped.
    mountNotifier.setHoming(false);
    // Ends a slew watch the same way: the slew command then reports that it
    // was stopped instead of waiting for an arrival that will not come.
    _slewWatchReleasedReason = null;
    _slewWatchGeneration++;
    _ports.slewProgress(null);
    await _backend.mountAbort(deviceId);
    mountNotifier.setSlewing(false);
  }

  /// Send the mount home and watch until it is there.
  ///
  /// Homing never parks and never unparks: a parked mount is refused here
  /// rather than unparked behind the operator's back, and the parked flag is
  /// left alone afterward. Tracking is left as the driver leaves it.
  ///
  /// Completes only once [MountHomeWatcher] has seen the mount move and stop;
  /// a driver that accepts FindHome and does nothing is reported as a failure,
  /// not a home. Abort slew stops it (see [abortSlew]).
  Future<MountHomeOutcome> findHome() async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }

    final mountNotifier = _ports.mountSink;
    final operationsNotifier = _ports.operations;

    final before = await _backend.getMountStatus(deviceId);
    if (before.parked) {
      throw const MountHomeException(
        'The mount is parked. Unpark it before sending it home.',
      );
    }

    mountNotifier.setHoming(true);
    final operationId = operationsNotifier.startOperation(
      type: OperationType.homeMount,
      description: 'Sending the mount to its home position',
      canCancel: true,
    );

    try {
      _noteGuiderForMove(await _backend.mountFindHome(deviceId), 'home');
      final watcher = _ports.homeWatchers(
        readStatus: () => _backend.getMountStatus(deviceId),
        // Abort slew clears the homing flag; that is the operator stopping it.
        isCancelled: () => !_ports.mount.isHoming,
      );
      final MountHomeOutcome outcome;
      try {
        outcome = await watcher.watch(before);
      } on MountHomeException catch (e) {
        if (e.message == MountHomeWatcher.didNotMoveMessage) {
          // A driver that ignored Home may still start late; stop it so it
          // cannot move unwatched. Best effort: the report that it did not
          // move is the error the operator needs.
          try {
            await _backend.mountAbort(deviceId);
          } catch (abortError) {
            _ports.log(
              (l) => l.warning(
                'Mount $deviceId ignored Home; the follow-up abort also '
                'failed: $abortError',
                source: 'DeviceService',
              ),
            );
          }
        }
        rethrow;
      }
      mountNotifier.setHomeUnconfirmed(outcome == MountHomeOutcome.unconfirmed);
      return outcome;
    } finally {
      mountNotifier.setHoming(false);
      operationsNotifier.completeOperation(
        OperationType.homeMount,
        operationId: operationId,
      );
    }
  }

  /// Store the mount's current position as its park position. Nothing moves
  /// and the parked flag is untouched; the native side refuses a driver that
  /// cannot set park and a mount that is slewing.
  Future<void> setParkHere() async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw Exception('No mount connected');
    }
    await _backend.mountSetPark(deviceId);
  }

  Future<void> pulseGuide({
    required String direction,
    required int durationMs,
  }) async {
    final deviceId = await _getMountDeviceId();
    if (deviceId == null) {
      throw Exception('No mount connected');
    }

    await _backend.mountPulseGuide(
      deviceId: deviceId,
      direction: direction,
      durationMs: durationMs,
    );
  }
}
