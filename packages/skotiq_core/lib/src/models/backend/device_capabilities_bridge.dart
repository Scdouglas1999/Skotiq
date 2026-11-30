/// Device capabilities as the FFI backend reads them from the bridge. The
/// mappers are generated (`device_capabilities_bridge.g.dart`); the bridge
/// contract test (`test/models/backend/device_bridge_contract_test.dart`)
/// constructs every FRB capability type here with named arguments.
library;

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import '../equipment/equipment_models.dart' show ShutterStatus;
import 'device_capabilities.dart';
import 'device_status_bridge.dart' show trackingRateFromBridge;

part 'device_capabilities_bridge.g.dart';

/// A dome that reports no shutter reads [ShutterStatus.unknown].
ShutterStatus shutterStatusFromBridge(bridge.ShutterStatus? s) => switch (s) {
  bridge.ShutterStatus.open => ShutterStatus.open,
  bridge.ShutterStatus.closed => ShutterStatus.closed,
  bridge.ShutterStatus.opening => ShutterStatus.opening,
  bridge.ShutterStatus.closing => ShutterStatus.closing,
  bridge.ShutterStatus.unknown || null => ShutterStatus.unknown,
};
