part of '../ffi_backend.dart';

mixin _FfiAccessoryOperations on _FfiBackendBase
    implements AccessoryDeviceBackend {
  @override
  Future<HardwareDomeStatus> getHardwareDomeStatus(String deviceId) async {
    final status = await readDomeStatus(deviceId);
    if (!status.connected) {
      throw StateError('Dome $deviceId reported disconnected');
    }
    return HardwareDomeStatus.fromReading(status);
  }

  @override
  Future<DomeStatusReading> readDomeStatus(String deviceId) async {
    final status = await bridge.apiGetDomeStatus(deviceId: deviceId);
    return DomeStatusReading(
      connected: status.connected,
      azimuth: status.azimuth,
      altitude: status.altitude,
      shutter: switch (status.shutterStatus) {
        bridge.ShutterState.open => ShutterStatus.open,
        bridge.ShutterState.closed => ShutterStatus.closed,
        bridge.ShutterState.opening => ShutterStatus.opening,
        bridge.ShutterState.closing => ShutterStatus.closing,
        bridge.ShutterState.error => ShutterStatus.error,
        bridge.ShutterState.unknown => ShutterStatus.unknown,
      },
      slewing: status.slewing,
      atHome: status.atHome,
      atPark: status.atPark,
      canSetAltitude: status.canSetAltitude,
      canSetAzimuth: status.canSetAzimuth,
      canSetShutter: status.canSetShutter,
      canSlave: status.canSlave,
      isSlaved: status.isSlaved,
    );
  }

  @override
  Future<({int count, List<SwitchChannelInfo> channels})> readSwitchChannels(
    String deviceId,
  ) async {
    final caps = await bridge.apiGetSwitchCapabilities(deviceId: deviceId);
    return (
      count: caps.switchCount,
      channels: [
        for (final s in caps.switches)
          SwitchChannelInfo(
            index: s.index,
            name: s.name,
            description: s.description,
            isBoolean: s.isBoolean,
            minValue: s.minValue,
            maxValue: s.maxValue,
            step: s.step,
            canWrite: s.canWrite,
          ),
      ],
    );
  }

  @override
  Future<double> readSwitchValue(String deviceId, int switchId) =>
      bridge.apiSwitchGetValue(deviceId: deviceId, switchId: switchId);

  @override
  Future<int> switchChannelCount(String deviceId) =>
      bridge.apiSwitchGetMax(deviceId: deviceId);

  @override
  Future<String> switchChannelName(String deviceId, int switchId) =>
      bridge.apiSwitchGetName(deviceId: deviceId, switchId: switchId);

  @override
  Future<bool> readSwitchState(String deviceId, int switchId) =>
      bridge.apiSwitchGetState(deviceId: deviceId, switchId: switchId);

  @override
  Future<void> writeSwitchState(String deviceId, int switchId, bool state) =>
      bridge.apiSwitchSetState(
        deviceId: deviceId,
        switchId: switchId,
        state: state,
      );

  @override
  Future<void> writeSwitchValue(String deviceId, int switchId, double value) =>
      bridge.apiSwitchSetValue(
        deviceId: deviceId,
        switchId: switchId,
        value: value,
      );

  @override
  Future<CoverCalibratorReading> readCoverCalibrator(String deviceId) async {
    final status = await bridge.apiCoverCalibratorGetStatus(deviceId: deviceId);
    return CoverCalibratorReading(
      connected: status.connected,
      cover: switch (status.coverState) {
        bridge.CoverStatus.notPresent => CoverStatus.notPresent,
        bridge.CoverStatus.closed => CoverStatus.closed,
        bridge.CoverStatus.moving => CoverStatus.moving,
        bridge.CoverStatus.open => CoverStatus.open,
        bridge.CoverStatus.unknown => CoverStatus.unknown,
        bridge.CoverStatus.error => CoverStatus.error,
      },
      calibrator: switch (status.calibratorState) {
        bridge.CalibratorStatus.notPresent => CalibratorStatus.notPresent,
        bridge.CalibratorStatus.off => CalibratorStatus.off,
        bridge.CalibratorStatus.notReady => CalibratorStatus.notReady,
        bridge.CalibratorStatus.ready => CalibratorStatus.ready,
        bridge.CalibratorStatus.unknown => CalibratorStatus.unknown,
        bridge.CalibratorStatus.error => CalibratorStatus.error,
      },
      brightness: status.brightness,
      maxBrightness: status.maxBrightness,
    );
  }
}
