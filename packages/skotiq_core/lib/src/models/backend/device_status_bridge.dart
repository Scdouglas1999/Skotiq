/// Device status as the FFI backend reads it from the bridge. The mappers
/// are generated (`device_status_bridge.g.dart`); the bridge contract test
/// (`test/models/backend/device_bridge_contract_test.dart`) constructs every
/// FRB status type here with named arguments.
library;

import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;

import 'device_capabilities.dart' show TrackingRate;
import 'device_status.dart';
import 'device_types.dart' show CameraState, PierSide;

part 'device_status_bridge.g.dart';

CameraState cameraStateFromBridge(bridge.CameraState s) {
  switch (s) {
    case bridge.CameraState.idle:
      return CameraState.idle;
    case bridge.CameraState.waiting:
      return CameraState.waiting;
    case bridge.CameraState.exposing:
      return CameraState.exposing;
    case bridge.CameraState.reading:
      return CameraState.reading;
    case bridge.CameraState.downloading:
      return CameraState.download;
    case bridge.CameraState.error:
      return CameraState.error;
  }
}

/// Serialize a flutter_rust_bridge [FieldAvailability] to the stable wire
/// string the headless API and clients expect ('available' / 'unsupported' /
/// `error: <reason>`). Using `.toString()` would leak the Dart class name
/// ('FieldAvailability.available()') into the JSON contract.
String fieldAvailabilityToWire(bridge.FieldAvailability v) {
  return v.when(
    available: () => 'available',
    unsupported: () => 'unsupported',
    error: (reason) => 'error: $reason',
  );
}

PierSide pierSideFromBridge(bridge.PierSide s) {
  switch (s) {
    case bridge.PierSide.east:
      return PierSide.east;
    case bridge.PierSide.west:
      return PierSide.west;
    case bridge.PierSide.unknown:
      return PierSide.unknown;
  }
}

TrackingRate trackingRateFromBridge(bridge.TrackingRate r) {
  switch (r) {
    case bridge.TrackingRate.sidereal:
      return TrackingRate.sidereal;
    case bridge.TrackingRate.lunar:
      return TrackingRate.lunar;
    case bridge.TrackingRate.solar:
      return TrackingRate.solar;
    case bridge.TrackingRate.king:
      return TrackingRate.king;
    case bridge.TrackingRate.custom:
      return TrackingRate.custom;
  }
}
