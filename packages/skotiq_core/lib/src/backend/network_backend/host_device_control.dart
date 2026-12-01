part of '../network_backend.dart';

/// Device actions that only a linked imaging host can take for its client:
/// the camera warm-up it runs next to the camera, its switch channels, the
/// dome and cover readings a local process takes from the bridge, and the
/// list of devices the host knows about.
class HostDeviceControl extends _HostDomain {
  HostDeviceControl(super.link);

  /// Remote-only: start the gradual camera warm-up on the host, which runs
  /// the ramp next to the camera. Returns the host's outcome name (see
  /// `CameraWarmupOutcome`).
  Future<String> cameraStartHostWarmUp({double ratePerMin = 2.0}) async {
    final response = await _post(
      DeviceApi.cameraStartWarmUp,
      body: CameraWarmUpRequest(ratePerMin: ratePerMin).toJson(),
    );
    return CameraWarmUpState.fromJson(response).outcome ?? 'started';
  }

  /// Remote-only: stop the host's warm-up. With [restorePriorSetting] the
  /// cooler goes back to the set-point it held before the warm-up.
  Future<void> cameraCancelHostWarmUp({bool restorePriorSetting = true}) async {
    await _post(
      DeviceApi.cameraCancelWarmUp,
      body: CameraWarmUpCancelRequest(
        restorePriorSetting: restorePriorSetting,
      ).toJson(),
    );
  }

  /// Remote-only: whether the host is warming the camera.
  Future<bool> cameraHostIsWarming() async {
    final response = await _get(DeviceApi.cameraGetWarmUp);
    return CameraWarmUpState.fromJson(response).warming;
  }

  /// Set a switch channel: [value] is a `bool` for an on/off channel or a
  /// `num` for an analog one.
  Future<void> setSwitch({
    required String deviceId,
    required int switchId,
    required Object value,
  }) async {
    await _post(
      AuxiliaryApi.switchSet,
      body: SwitchSetRequest(
        deviceId: deviceId,
        switchId: switchId,
        value: value,
      ).toJson(),
    );
  }

  /// The channels of the host's switch [deviceId].
  Future<SwitchDeviceStatus> getSwitchStatus({
    required String deviceId,
  }) async => SwitchDeviceStatus.fromJson(
    await _get(AuxiliaryApi.switchStatus, query: {'deviceId': deviceId}),
  );

  Future<DomeCapabilities?> getDomeCapabilities(String deviceId) async {
    final json = await _get(
      DomeApi.capabilities,
      query: {'deviceId': deviceId},
    );
    return DomeCapabilities.fromJson(json);
  }

  /// The state of the host's cover/calibrator [deviceId].
  Future<CoverCalibratorStatusAnswer> getCoverStatus(String deviceId) async =>
      CoverCalibratorStatusAnswer.fromJson(
        await _get(AuxiliaryApi.coverStatus, query: {'deviceId': deviceId}),
      );

  /// `GET /api/devices`: the devices the host knows about.
  Future<KnownDevices> knownDevices() async =>
      KnownDevices.fromJson(await _get(DeviceDiscoveryApi.getDevices));
}
