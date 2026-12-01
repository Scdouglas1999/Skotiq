import '../push/push_delivery_targets.dart';

/// A device paired with the server this process runs.
class PairedDeviceRecord {
  const PairedDeviceRecord({
    required this.deviceId,
    required this.deviceName,
    required this.deviceType,
    required this.pairedAt,
    this.lastConnectedAt,
    this.isActive = true,
    this.authGrantSpec = 'control',
  });

  final String deviceId;

  /// The name the device gave when it paired, or the one it was renamed to.
  final String deviceName;

  /// "mobile", "tablet", "desktop" or "browser".
  final String deviceType;

  final DateTime pairedAt;

  final DateTime? lastConnectedAt;

  /// False once the device was revoked.
  final bool isActive;

  /// The access the device was granted: `view`, `control`, `admin`, or the
  /// host API's fine-grained `resource:level,...` form.
  final String authGrantSpec;
}

/// The paired devices and push registrations of the server this process
/// runs: the host's pairing database. Only a host app has one; the
/// implementation is `PairingDatabaseStore` in
/// `package:skotiq_remote_protocol/host_stores.dart`.
abstract interface class HostPairingStore {
  Future<List<PairedDeviceRecord>> activePairedDevices();

  /// Issues a pairing code, valid for five minutes.
  Future<String> startPairing();

  /// Whether [code] is still waiting for a device to use it.
  Future<bool> isPairingOutstanding(String code);

  Future<void> cancelPairing(String code);

  Future<void> revokeDevice(String deviceId);

  /// Revokes every paired device and answers how many were active.
  Future<int> revokeAllDevices();

  /// Renames [deviceId]; false when no such device is paired.
  Future<bool> renameDevice(String deviceId, String name);

  Future<void> deleteDevice(String deviceId);

  /// The phones registered for push with this server, and whether its
  /// delivery reaches them.
  Future<PushDeliveryTargets> pushDeliveryTargets();
}
