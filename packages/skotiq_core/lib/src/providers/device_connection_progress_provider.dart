/// Per-device "Connect All" progress state.
///
/// `DeviceService.connectAllFromProfile` emits a [DeviceConnectProgress]
/// for every device in the sweep. This provider materializes those events
/// into a `Map<deviceType, DeviceConnectProgress>` snapshot so UI widgets
/// (per-device chips, banners, etc.) can `ref.watch` the current status of
/// any single device-type without having to subscribe to the stream
/// themselves.
///
/// Lifecycle:
/// * `startSweep()` clears any prior snapshot and marks the sweep as
///   in-flight so the UI can hide stale entries from previous runs.
/// * `record(event)` is called by the caller for every stream event;
///   the latest event per device-type overwrites the prior one (so
///   `connecting → connected` updates the same map slot in place).
/// * `endSweep()` flips `isSweeping` to `false` while preserving the
///   per-device final state so the UI can still render the result.
/// * `clear()` resets the provider for a fresh run.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/device_exceptions.dart';
import '../services/device_connection_progress.dart';
import '../services/device_service/device_ports.dart'
    show DeviceConnectProgressSink;

/// StateNotifier that aggregates [DeviceConnectProgress] events into a
/// per-device-type snapshot.
class DeviceConnectionProgressNotifier
    extends StateNotifier<DeviceConnectionProgressState>
    implements DeviceConnectProgressSink {
  DeviceConnectionProgressNotifier()
    : super(DeviceConnectionProgressState.empty);

  /// Begin a new sweep. Clears the prior snapshot so stale chips from a
  /// previous "Connect All" don't bleed into this run.
  @override
  void startSweep({String source = 'Connect All'}) {
    state = DeviceConnectionProgressState(
      isSweeping: true,
      byDeviceType: const <String, DeviceConnectProgress>{},
      source: source,
    );
  }

  /// Record a single progress event. The latest event per device-type
  /// overwrites the prior one so transitions (`connecting → connected`)
  /// update the same UI slot in place.
  @override
  void record(DeviceConnectProgress event) {
    final next = Map<String, DeviceConnectProgress>.from(state.byDeviceType);
    next[event.deviceType] = event;
    state = state.copyWith(byDeviceType: next);
  }

  /// Mark the sweep as finished. The per-device snapshot is preserved so
  /// the UI can still display the final outcome until the user clears it,
  /// stamped with the time it finished so it reads as a record and not as the
  /// devices' current state.
  @override
  void endSweep({DateTime? at}) {
    state = state.copyWith(isSweeping: false, finishedAt: at ?? DateTime.now());
  }

  /// Reset to the empty state (no sweep, no per-device entries).
  void clear() {
    state = DeviceConnectionProgressState.empty;
  }
}

/// Riverpod provider exposing the [DeviceConnectionProgressNotifier].
///
/// UI widgets can `ref.watch(deviceConnectionProgressProvider)` to react
/// to per-device progress in real time; the equipment screen pushes events
/// into this provider as it drains
/// `DeviceService.connectAllFromProfile(profile)`.
final deviceConnectionProgressProvider =
    StateNotifierProvider<
      DeviceConnectionProgressNotifier,
      DeviceConnectionProgressState
    >((ref) => DeviceConnectionProgressNotifier());
