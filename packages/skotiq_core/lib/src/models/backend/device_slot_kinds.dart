/// What every device type's slot is, apart from where its state lives: its
/// wire spellings and how it is connected. The provider-side device table
/// (`providers/equipment/device_slots.dart`) adds the state to each.
library;

import 'device_types.dart';

class DeviceSlotKind {
  const DeviceSlotKind({
    required this.type,
    required this.wireNames,
    this.isCore = false,
    this.checksModel = false,
  });

  final DeviceType type;

  String get label => type.displayName;
  String get noun => type.noun;

  /// Lower-case spellings of this type on the wire (bridge events, the host
  /// API, remote-sync payloads). The first is the canonical one.
  final List<String> wireNames;

  /// Part of the imaging chain that the profile list summarizes as
  /// connection dots and a connected/total count.
  final bool isCore;

  /// Connect passes the profile's saved model so a positional id that now
  /// points at different hardware is refused.
  final bool checksModel;
}

/// Every device slot kind, in the order the app lists devices.
const List<DeviceSlotKind> deviceSlotKinds = [
  DeviceSlotKind(
    type: DeviceType.camera,
    wireNames: ['camera'],
    isCore: true,
    checksModel: true,
  ),
  DeviceSlotKind(
    type: DeviceType.mount,
    wireNames: ['mount'],
    isCore: true,
    checksModel: true,
  ),
  DeviceSlotKind(
    type: DeviceType.focuser,
    wireNames: ['focuser'],
    isCore: true,
    checksModel: true,
  ),
  DeviceSlotKind(
    type: DeviceType.filterWheel,
    wireNames: ['filterwheel', 'filter wheel'],
    isCore: true,
    checksModel: true,
  ),
  DeviceSlotKind(type: DeviceType.guider, wireNames: ['guider'], isCore: true),
  DeviceSlotKind(
    type: DeviceType.rotator,
    wireNames: ['rotator'],
    isCore: true,
    checksModel: true,
  ),
  DeviceSlotKind(type: DeviceType.dome, wireNames: ['dome']),
  DeviceSlotKind(type: DeviceType.weather, wireNames: ['weather']),
  DeviceSlotKind(
    type: DeviceType.safetyMonitor,
    wireNames: ['safetymonitor', 'safety monitor'],
  ),
  DeviceSlotKind(type: DeviceType.switch_, wireNames: ['switch', 'switch_']),
  DeviceSlotKind(
    type: DeviceType.coverCalibrator,
    wireNames: ['covercalibrator', 'cover calibrator'],
  ),
];

final Map<DeviceType, DeviceSlotKind> _kindByType = {
  for (final kind in deviceSlotKinds) kind.type: kind,
};

final Map<String, DeviceType> _typeByWireName = {
  for (final kind in deviceSlotKinds)
    for (final name in kind.wireNames) name: kind.type,
};

extension DeviceTypeSlotKind on DeviceType {
  DeviceSlotKind get slotKind => _kindByType[this]!;
}

/// Parse a device type as it arrives on the wire. Case-insensitive; anything
/// that is not a [DeviceSlotKind.wireNames] spelling is null, which callers
/// treat as "not one of ours".
DeviceType? deviceTypeFromWireName(String raw) =>
    _typeByWireName[raw.toLowerCase()];
