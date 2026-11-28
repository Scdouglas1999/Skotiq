import 'dart:async';

import '../backend/roles/device_backend.dart';
import '../models/equipment/equipment_models.dart'
    show CalibratorStatus, CoverStatus;
import '../models/flat_wizard/flat_wizard_state.dart' show FlatPanelView;

/// The commands and the status read a panel flat run needs from one
/// cover/calibrator.
abstract interface class FlatPanel {
  /// The panel's name as the operator knows it.
  String get name;

  Future<CoverCalibratorReading> read();

  Future<void> closeCover();

  Future<void> openCover();

  Future<void> lightOn(int brightness);

  Future<void> lightOff();
}

/// A connected cover/calibrator driven through the device backend.
class DeviceFlatPanel implements FlatPanel {
  DeviceFlatPanel({
    required this.deviceId,
    required this.name,
    required DeviceBackend commands,
    required AccessoryDeviceBackend status,
  }) : _commands = commands,
       _status = status;

  final String deviceId;

  @override
  final String name;

  final DeviceBackend _commands;
  final AccessoryDeviceBackend _status;

  @override
  Future<CoverCalibratorReading> read() =>
      _status.readCoverCalibrator(deviceId);

  @override
  Future<void> closeCover() => _commands.coverClose(deviceId);

  @override
  Future<void> openCover() => _commands.coverOpen(deviceId);

  @override
  Future<void> lightOn(int brightness) =>
      _commands.calibratorOn(deviceId, brightness);

  @override
  Future<void> lightOff() => _commands.calibratorOff(deviceId);
}

/// A panel step that failed, in words the operator can act on.
class FlatPanelException implements Exception {
  const FlatPanelException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One panel flat run's use of the panel: close the cover and light the
/// panel at the start, set each brightness, then turn the light off and put
/// the cover back at the end.
///
/// The cover moves only in [prepare] and [finish], so only when the operator
/// starts or ends panel flats. [finish] opens the cover again only when
/// [prepare] closed it.
class FlatPanelSession {
  FlatPanelSession(
    this.panel, {
    this.onChanged,
    this.coverTimeout = const Duration(seconds: 60),
    this.lightTimeout = const Duration(seconds: 30),
    this.pollInterval = const Duration(milliseconds: 250),
  });

  final FlatPanel panel;

  /// Called with each new reading or step.
  final void Function(FlatPanelView view)? onChanged;

  final Duration coverTimeout;
  final Duration lightTimeout;
  final Duration pollInterval;

  FlatPanelView? _view;
  bool _closedCover = false;
  bool _lightCommanded = false;

  /// The panel as last read.
  FlatPanelView? get view => _view;

  /// The highest brightness the panel accepts, known once [prepare] has
  /// accepted the panel.
  late final int maxBrightness;

  /// Read the panel, close its cover when it has one, and leave the light
  /// off. Throws [FlatPanelException] when the panel cannot take flats.
  Future<void> prepare({bool Function()? cancelled}) async {
    final reading = await _read();
    if (!reading.connected) {
      throw FlatPanelException('${panel.name} is not connected.');
    }
    if (reading.calibrator == CalibratorStatus.notPresent) {
      throw FlatPanelException(
        '${panel.name} has no light to take flats with.',
      );
    }
    if (reading.calibrator == CalibratorStatus.error) {
      throw FlatPanelException(
        '${panel.name} reports a light error. Check the panel.',
      );
    }
    if (reading.maxBrightness < 1) {
      throw FlatPanelException(
        '${panel.name} did not report a usable brightness range.',
      );
    }
    maxBrightness = reading.maxBrightness;
    switch (reading.cover) {
      case CoverStatus.notPresent:
      case CoverStatus.closed:
        break;
      case CoverStatus.error:
        throw FlatPanelException(
          '${panel.name} reports a cover error. Check the cover before '
          'taking flats.',
        );
      case CoverStatus.unknown:
      case CoverStatus.moving:
        throw FlatPanelException(
          '${panel.name} cannot say where its cover is. Close it from '
          'Equipment, then start again.',
        );
      case CoverStatus.open:
        if (cancelled != null && cancelled()) return;
        _publish(activity: 'Closing the cover');
        await panel.closeCover();
        _closedCover = true;
        await _waitForCover(CoverStatus.closed, cancelled);
    }
    _publish(activity: null);
  }

  /// Light the panel at [brightness] and wait until it reads ready.
  Future<void> setBrightness(int brightness) async {
    _publish(activity: 'Setting brightness $brightness');
    _lightCommanded = true;
    await panel.lightOn(brightness);
    final deadline = DateTime.now().add(lightTimeout);
    while (true) {
      final reading = await _read();
      if (!reading.connected) {
        throw FlatPanelException('${panel.name} disconnected.');
      }
      if (reading.calibrator == CalibratorStatus.error) {
        throw FlatPanelException(
          '${panel.name} reports a light error at brightness $brightness.',
        );
      }
      if (reading.calibrator == CalibratorStatus.ready) break;
      if (DateTime.now().isAfter(deadline)) {
        throw FlatPanelException(
          '${panel.name} did not report ready within '
          '${lightTimeout.inSeconds} s at brightness $brightness.',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
    _publish(activity: null);
  }

  /// Turn the light off and, unless [leaveCoverClosed], open the cover again
  /// when [prepare] closed it. Every step is tried; the problems come back as
  /// plain sentences, empty when all went well.
  Future<List<String>> finish({required bool leaveCoverClosed}) async {
    final problems = <String>[];
    if (_lightCommanded) {
      _publish(activity: 'Turning the light off');
      try {
        await panel.lightOff();
        await _waitForLight(CalibratorStatus.off);
      } on Object catch (error) {
        problems.add('The panel light may still be on: $error');
      }
    }
    if (_closedCover && !leaveCoverClosed) {
      _publish(activity: 'Opening the cover');
      try {
        await panel.openCover();
        await _waitForCover(CoverStatus.open, null);
      } on Object catch (error) {
        problems.add('The cover did not open: $error');
      }
    }
    try {
      await _read();
    } on Object {
      // The view keeps the last reading; the problems above say what failed.
    }
    _publish(activity: null);
    return problems;
  }

  Future<CoverCalibratorReading> _read() async {
    final CoverCalibratorReading reading;
    try {
      reading = await panel.read();
    } on Object catch (error) {
      throw FlatPanelException('${panel.name} stopped answering ($error).');
    }
    _view = FlatPanelView(
      name: panel.name,
      cover: reading.cover,
      light: reading.calibrator,
      brightness: reading.brightness,
      maxBrightness: reading.maxBrightness,
      activity: _view?.activity,
    );
    onChanged?.call(_view!);
    return reading;
  }

  Future<CoverCalibratorReading> _waitForCover(
    CoverStatus target,
    bool Function()? cancelled,
  ) async {
    final deadline = DateTime.now().add(coverTimeout);
    while (true) {
      final reading = await _read();
      if (reading.cover == target) return reading;
      if (reading.cover == CoverStatus.error) {
        throw FlatPanelException('${panel.name} reports a cover error.');
      }
      if (DateTime.now().isAfter(deadline)) {
        throw FlatPanelException(
          'The cover did not reach ${target.name} within '
          '${coverTimeout.inSeconds} s.',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  Future<void> _waitForLight(CalibratorStatus target) async {
    final deadline = DateTime.now().add(lightTimeout);
    while (true) {
      final reading = await _read();
      if (reading.calibrator == target) return;
      if (DateTime.now().isAfter(deadline)) {
        throw FlatPanelException(
          'The light did not report ${target.name} within '
          '${lightTimeout.inSeconds} s.',
        );
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  void _publish({required String? activity}) {
    final base = _view ?? FlatPanelView(name: panel.name);
    _view = base.copyWith(activity: activity);
    onChanged?.call(_view!);
  }
}
