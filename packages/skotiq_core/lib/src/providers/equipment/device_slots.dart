/// The device table: one entry per device type.
///
/// Everything that is the same question asked of every device type (its wire
/// spellings, where its state lives, who reconnects it) is answered here; its
/// name is on [DeviceType] itself. Adding a device type means adding the enum
/// value, one [DeviceSlot] below, its state notifier, and whatever is unique
/// to it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/backend/device_slot_kinds.dart';
import '../../models/backend/device_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../device_heartbeat_health_provider.dart';
import 'camera_state_provider.dart';
import 'cover_calibrator_state_provider.dart';
import '../../services/device_service/device_ports.dart'
    show DeviceConnectionNotifier;
import 'device_slot_readings.dart';
import 'dome_state_provider.dart';
import 'filter_wheel_state_provider.dart';
import 'focuser_state_provider.dart';
import 'guider_state_provider.dart';
import 'mount_state_provider.dart';
import 'rotator_state_provider.dart';
import 'safety_monitor_state_provider.dart';
import 'switch_state_provider.dart';
import 'weather_state_provider.dart';

/// A [DeviceSlotKind] with where its state lives.
class DeviceSlot {
  const DeviceSlot({
    required this.kind,
    required this.state,
    required this.notifier,
    this.readings,
  });

  final DeviceSlotKind kind;

  DeviceType get type => kind.type;
  String get label => kind.label;
  String get noun => kind.noun;
  List<String> get wireNames => kind.wireNames;
  bool get isCore => kind.isCore;
  bool get checksModel => kind.checksModel;

  final ProviderBase<DeviceSlotState<Object?>> state;
  final ProviderListenable<DeviceConnectionNotifier> notifier;

  /// The readings a linked client's card takes from the host with the
  /// slot's connection state; null for a slot that mirrors its connection
  /// only. The guider has none: its readings follow the host's guiding
  /// events, which a client receives itself.
  final SlotReadings<Object?>? readings;
}

/// Every device slot, in the order the app lists devices.
final List<DeviceSlot> deviceSlots = List.unmodifiable([
  DeviceSlot(
    kind: DeviceType.camera.slotKind,
    state: cameraStateProvider,
    notifier: cameraStateProvider.notifier,
    readings: cameraReadings,
  ),
  DeviceSlot(
    kind: DeviceType.mount.slotKind,
    state: mountStateProvider,
    notifier: mountStateProvider.notifier,
    readings: mountReadings,
  ),
  DeviceSlot(
    kind: DeviceType.focuser.slotKind,
    state: focuserStateProvider,
    notifier: focuserStateProvider.notifier,
    readings: focuserReadings,
  ),
  DeviceSlot(
    kind: DeviceType.filterWheel.slotKind,
    state: filterWheelStateProvider,
    notifier: filterWheelStateProvider.notifier,
    readings: filterWheelReadings,
  ),
  DeviceSlot(
    kind: DeviceType.guider.slotKind,
    state: guiderStateProvider,
    notifier: guiderStateProvider.notifier,
  ),
  DeviceSlot(
    kind: DeviceType.rotator.slotKind,
    state: rotatorStateProvider,
    notifier: rotatorStateProvider.notifier,
    readings: rotatorReadings,
  ),
  DeviceSlot(
    kind: DeviceType.dome.slotKind,
    state: domeStateProvider,
    notifier: domeStateProvider.notifier,
  ),
  DeviceSlot(
    kind: DeviceType.weather.slotKind,
    state: weatherStateProvider,
    notifier: weatherStateProvider.notifier,
  ),
  DeviceSlot(
    kind: DeviceType.safetyMonitor.slotKind,
    state: safetyMonitorStateProvider,
    notifier: safetyMonitorStateProvider.notifier,
  ),
  DeviceSlot(
    kind: DeviceType.switch_.slotKind,
    state: switchStateProvider,
    notifier: switchStateProvider.notifier,
  ),
  DeviceSlot(
    kind: DeviceType.coverCalibrator.slotKind,
    state: coverCalibratorStateProvider,
    notifier: coverCalibratorStateProvider.notifier,
  ),
]);

final Map<DeviceType, DeviceSlot> _slotByType = {
  for (final slot in deviceSlots) slot.type: slot,
};

extension DeviceTypeSlot on DeviceType {
  DeviceSlot get slot => _slotByType[this]!;
}

/// The live state of [deviceType]'s slot.
DeviceSlotState<Object?> readDeviceSlot(
  ProviderContainer container,
  DeviceType deviceType,
) => container.read(deviceType.slot.state);

/// The name [deviceType]'s card shows, or null when the slot has none.
String? readDeviceSlotName(
  ProviderContainer container,
  DeviceType deviceType,
) => readDeviceSlot(container, deviceType).deviceName;

/// The notifier that drives [deviceType]'s slot.
DeviceConnectionNotifier readDeviceConnectionNotifier(
  ProviderContainer container,
  DeviceType deviceType,
) => container.read(deviceType.slot.notifier);

/// Put every slot back to disconnected and forget the heartbeat health.
///
/// Called when the active backend is swapped, so no card keeps showing a
/// device as connected against a backend that never opened it.
void resetAllEquipmentStateNotifiers(ProviderContainer container) {
  for (final slot in deviceSlots) {
    container.read(slot.notifier).setDisconnected();
  }
  try {
    container.read(deviceHeartbeatHealthProvider.notifier).clearAll();
  } on Object {
    // The heartbeat provider can be mid-disposal during shutdown.
  }
}
