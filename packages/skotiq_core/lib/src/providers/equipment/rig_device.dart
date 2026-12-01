import '../../models/backend/device_info.dart';
import '../../models/backend/device_types.dart';
import '../backend_provider.dart';
import '../profiles_provider.dart' show activeEquipmentProfileProvider;
import '../rig_activity.dart' show RigRead;
import 'device_slots.dart';

/// The connected device of [type] a command goes to when its caller names
/// none, or null when there is none to pick.
Future<String?> rigDeviceId(RigRead read, DeviceType type) async {
  final connected = await read(deviceBackendProvider).getConnectedDevices();
  return rigDeviceAmong(read, connected, type)?.id;
}

/// The device of [type] among [connected] that [rigDeviceId] picks.
DeviceInfo? rigDeviceAmong(
  RigRead read,
  Iterable<DeviceInfo> connected,
  DeviceType type,
) => pickRigDevice(
  connected.where((device) => device.deviceType == type),
  profileId: read(activeEquipmentProfileProvider)?.deviceIdFor(type),
  slotId: read(type.slot.state).deviceId,
);

/// The rig's device among [candidates] (all of one type): the active
/// profile's ([profileId]) when it is connected, else the one the app's device
/// slot holds ([slotId]), else the first candidate. Null when there is none.
DeviceInfo? pickRigDevice(
  Iterable<DeviceInfo> candidates, {
  String? profileId,
  String? slotId,
}) {
  for (final id in [profileId, slotId]) {
    if (id == null || id.isEmpty) continue;
    for (final device in candidates) {
      if (device.id == id) return device;
    }
  }
  return candidates.firstOrNull;
}
