/// Device capabilities as the FFI backend reads them from the bridge. The
/// mappers are generated (`device_capabilities_bridge.g.dart`); the bridge
/// contract test (`test/models/backend/device_bridge_contract_test.dart`)
/// constructs every FRB capability type here with named arguments.
library;

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import 'device_capabilities.dart';
import 'device_status_bridge.dart' show trackingRateFromBridge;

part 'device_capabilities_bridge.g.dart';

MountMoveRate mountMoveRateFromBridge(bridge.MoveRate b) => MountMoveRate(
  label: b.label,
  minDegS: b.minDegS,
  maxDegS: b.maxDegS,
  index: b.index,
);
