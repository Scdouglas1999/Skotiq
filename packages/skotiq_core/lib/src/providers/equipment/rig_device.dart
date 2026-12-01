import '../../models/backend/device_info.dart';
import '../../models/backend/device_types.dart';
import '../backend_provider.dart';
import '../rig_activity.dart' show RigRead;

/// The connected device of [type] a command goes to when its caller names
/// none, or null when there is none to pick.
Future<String?> rigDeviceId(RigRead read, DeviceType type) async {
  final connected = await read(deviceBackendProvider).getConnectedDevices();
  return rigDeviceAmong(connected, type)?.id;
}

/// The device of [type] among [connected] that [rigDeviceId] picks.
DeviceInfo? rigDeviceAmong(Iterable<DeviceInfo> connected, DeviceType type) {
  for (final device in connected) {
    if (device.deviceType == type) return device;
  }
  return null;
}
