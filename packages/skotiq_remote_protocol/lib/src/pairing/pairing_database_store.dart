import '../auth/token_manager.dart';
import '../database/pairing_database.dart';
import '../push/push_delivery_targets.dart';
import '../rest/push.dart' show PushPlatform;
import 'host_pairing_store.dart';

/// [HostPairingStore] over the host's pairing database.
class PairingDatabaseStore implements HostPairingStore {
  /// [deliveryChannel] answers what the host's push delivery does with an
  /// alert; without it the store reports none. The store does not close
  /// [database].
  PairingDatabaseStore(
    this.database, {
    Future<PushDeliveryChannel> Function()? deliveryChannel,
  }) : _tokens = TokenManager(database),
       _deliveryChannel = deliveryChannel ?? _noDeliveryChannel;

  final PairingDatabase database;
  final TokenManager _tokens;
  final Future<PushDeliveryChannel> Function() _deliveryChannel;

  @override
  Future<List<PairedDeviceRecord>> activePairedDevices() async => [
    for (final device in await _tokens.getActivePairedDevices())
      PairedDeviceRecord(
        deviceId: device.deviceId,
        deviceName: device.deviceName,
        deviceType: device.deviceType,
        pairedAt: device.pairedAt,
        lastConnectedAt: device.lastConnectedAt,
        isActive: device.isActive,
        authGrantSpec: device.authGrantSpec,
      ),
  ];

  @override
  Future<String> startPairing() => _tokens.startPairing();

  @override
  Future<bool> isPairingOutstanding(String code) async {
    final session = await database.getPairingSession(code);
    return session != null && !session.isUsed;
  }

  @override
  Future<void> cancelPairing(String code) => _tokens.cancelPairing(code);

  @override
  Future<void> revokeDevice(String deviceId) => _tokens.revokeDevice(deviceId);

  @override
  Future<int> revokeAllDevices() => _tokens.revokeAllDevices();

  @override
  Future<bool> renameDevice(String deviceId, String name) =>
      _tokens.renameDevice(deviceId, name);

  @override
  Future<void> deleteDevice(String deviceId) => _tokens.deleteDevice(deviceId);

  @override
  Future<PushDeliveryTargets> pushDeliveryTargets() async =>
      pushDeliveryTargetsOf(database, channel: await _deliveryChannel());
}

Future<PushDeliveryChannel> _noDeliveryChannel() async =>
    PushDeliveryChannel.none;

/// The push tokens registered in [database], counted per platform and per
/// device, with the host's delivery [channel].
Future<PushDeliveryTargets> pushDeliveryTargetsOf(
  PairingDatabase database, {
  required PushDeliveryChannel channel,
}) async {
  final tokens = await database.getAllPushTokens();
  final deviceIds = <String>{};
  var fcm = 0;
  var apns = 0;
  for (final token in tokens) {
    deviceIds.add(token.deviceId);
    switch (PushPlatform.fromWire(token.platform)) {
      case PushPlatform.fcm:
        fcm++;
      case PushPlatform.apns:
        apns++;
      case null:
    }
  }
  return PushDeliveryTargets(
    registeredDeviceCount: deviceIds.length,
    fcmTokenCount: fcm,
    apnsTokenCount: apns,
    channel: channel,
  );
}
