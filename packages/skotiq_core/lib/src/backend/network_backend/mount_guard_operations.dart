part of '../network_backend.dart';

/// The host's mount motion guard over REST (`/api/mount/guard*`).
mixin _NetworkBackendMountGuardOperations on NetworkBackendTransport
    implements MountGuardBackend {
  @override
  Future<List<MountGuardEntry>> mountGuardState() async {
    final json = await _get(DeviceApi.mountGuardState);
    final mounts = json['mounts'];
    if (mounts is! List) {
      throw const FormatException('The host answered without a mounts list');
    }
    return [
      for (final m in mounts)
        if (m is Map<String, dynamic>) MountGuardEntry.fromJson(m),
    ];
  }

  @override
  Future<void> mountGuardAcknowledgeFault(String deviceId) async {
    await _post(
      DeviceApi.mountGuardAcknowledge,
      body: DeviceCommand(deviceId).toJson(),
    );
  }

  @override
  Future<void> mountGuardConfirmRehomed(String deviceId) async {
    await _post(
      DeviceApi.mountGuardConfirmHome,
      body: DeviceCommand(deviceId).toJson(),
    );
  }

  @override
  Future<MountGuardSolveResult> mountGuardSolve(
    String deviceId, {
    String? cameraId,
    double exposureSecs = 5,
  }) async {
    final json = await _post(
      DeviceApi.mountGuardSolve,
      body: MountGuardSolveRequest(
        deviceId: deviceId,
        cameraId: cameraId,
        exposureSecs: exposureSecs,
      ).toJson(),
    );
    return MountGuardSolveResult.fromJson(json);
  }

  @override
  Future<void> mountGuardRecoverySync(
    String deviceId,
    double raHours,
    double decDegrees,
  ) async {
    await _post(
      DeviceApi.mountGuardRecoverySync,
      body: MountGuardRecoverySyncRequest(
        deviceId: deviceId,
        raHours: raHours,
        decDegrees: decDegrees,
      ).toJson(),
    );
  }

  @override
  Future<void> mountGuardSetAutoSyncResume(bool enabled) async {
    // The host owns this setting and pushes it to its own guard; a client
    // changes it through the mirrored app settings.
  }
}
