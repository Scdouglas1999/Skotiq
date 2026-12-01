// Capability-driven UI provider layer.
//
// This file is a Riverpod facade over the device capability queries exposed
// by `SkotiqBackend.getXCapabilities`. It exists so per-device UI widgets
// can gate controls (cooling toggle, mount park button, dome shutter, etc.)
// on whether the connected driver actually reports support for them.
//
// Why a separate file from `providers/capability_provider.dart`:
//   * The older provider exposes data only and lets every call site decide
//     how to treat null/error — most use a fail-OPEN default (`?? true`).
//   * This file adds an explicit fail-CLOSED helper (`gateCapability`)
//     because shipping a dead button is worse than hiding a real one. A
//     missing capability is a loud signal, not a fallback.
//   * It also adds a Dome capability provider (the legacy file has none) and
//     a reconnect-aware invalidator so connecting a different physical
//     device flushes stale capability data.
//
// Refresh model:
//   * Each provider is a `FutureProvider.family<…?, String>` keyed by
//     deviceId. When the deviceId changes (different device selected), Riverpod
//     rebuilds with the new key automatically — no manual invalidation needed.
//   * For same-deviceId reconnects (e.g., USB reconnect bumping the cooler
//     state), the equipment state notifier is responsible for invalidating
//     the matching capability provider on the connected transition. That
//     hook is installed by `installCapabilityRefreshOnConnect(ref)`, which
//     should be wired during app bootstrap.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge_diag;
import 'package:skotiq_remote_protocol/wire_models.dart'
    show CoverCalibratorStatusAnswer;

import '../host_role.dart';
import '../../backend/remote_host.dart';
import '../../models/backend/device_capabilities.dart';
import '../../models/backend/device_capabilities_bridge.dart'
    show domeCapabilitiesFromBridge;
import '../../models/equipment/equipment_models.dart';
import '../backend_provider.dart';
import '../logging_service_provider.dart';
import 'camera_state_provider.dart';
import 'cover_calibrator_state_provider.dart';
import 'dome_state_provider.dart';
import 'filter_wheel_state_provider.dart';
import 'focuser_state_provider.dart';
import 'mount_state_provider.dart';
import 'rotator_state_provider.dart';

// Capability providers — typed-Dart returns, null on query failure.

/// Camera capabilities for [deviceId].
///
/// Returns null when:
///   * deviceId is empty (no device selected)
///   * the backend's capability query returned null (driver couldn't be queried)
///
/// Throws when the backend's capability query itself threw (e.g., bridge
/// crash). Callers MUST treat a thrown future as "capability unknown" and
/// fail closed — see [gateCapability].
final equipmentCameraCapabilitiesProvider =
    FutureProvider.family<CameraCapabilities?, String>((ref, deviceId) async {
      if (deviceId.isEmpty) return null;
      final backend = ref.watch(deviceBackendProvider);
      return backend.getCameraCapabilities(deviceId);
    });

/// Mount capabilities for [deviceId]. See [equipmentCameraCapabilitiesProvider].
final equipmentMountCapabilitiesProvider =
    FutureProvider.family<MountCapabilities?, String>((ref, deviceId) async {
      if (deviceId.isEmpty) return null;
      final backend = ref.watch(deviceBackendProvider);
      return backend.getMountCapabilities(deviceId);
    });

/// Focuser capabilities for [deviceId]. See [equipmentCameraCapabilitiesProvider].
final equipmentFocuserCapabilitiesProvider =
    FutureProvider.family<FocuserCapabilities?, String>((ref, deviceId) async {
      if (deviceId.isEmpty) return null;
      final backend = ref.watch(deviceBackendProvider);
      return backend.getFocuserCapabilities(deviceId);
    });

/// Filter wheel capabilities for [deviceId]. See [equipmentCameraCapabilitiesProvider].
final equipmentFilterWheelCapabilitiesProvider =
    FutureProvider.family<FilterWheelCapabilities?, String>((
      ref,
      deviceId,
    ) async {
      if (deviceId.isEmpty) return null;
      final backend = ref.watch(deviceBackendProvider);
      return backend.getFilterWheelCapabilities(deviceId);
    });

/// Rotator capabilities for [deviceId]. See [equipmentCameraCapabilitiesProvider].
final equipmentRotatorCapabilitiesProvider =
    FutureProvider.family<RotatorCapabilities?, String>((ref, deviceId) async {
      if (deviceId.isEmpty) return null;
      final backend = ref.watch(deviceBackendProvider);
      return backend.getRotatorCapabilities(deviceId);
    });

/// Reads a dome's capabilities: this process's driver, or the linked host's
/// `GET /api/dome/capabilities`.
typedef DomeCapabilityFetcher =
    Future<DomeCapabilities?> Function(String deviceId);

/// Injection point for tests. Restored to the production fetcher by default.
///
/// Tests overwrite this in `setUp` to avoid loading the native FFI shim.
/// The fetcher returns `null` on "capability unknown" and throws on
/// catastrophic failure — the same contract as the other backend.getXCapabilities
/// methods.
final domeCapabilityFetcherProvider = hostRoleProvider<DomeCapabilityFetcher>(
  here: (_) => (deviceId) async {
    final caps = await bridge_diag.apiGetDomeCapabilities(deviceId: deviceId);
    return domeCapabilitiesFromBridge(caps);
  },
  linked: (_, host) => host.devices.getDomeCapabilities,
);

/// Dome capabilities for [deviceId].
///
/// Bridges the typed FRB struct into the pure-Dart [DomeCapabilities] used
/// elsewhere. Same null/throw semantics as the other capability providers.
final equipmentDomeCapabilitiesProvider =
    FutureProvider.family<DomeCapabilities?, String>((ref, deviceId) async {
      if (deviceId.isEmpty) return null;
      final fetcher = ref.watch(domeCapabilityFetcherProvider);
      return fetcher(deviceId);
    });

/// Capability and live-status snapshot for a combined dust-cover/flat-panel
/// device. A device may implement either half, so presence is explicit.
class CoverCalibratorCapabilitySnapshot {
  final bool coverPresent;
  final bool calibratorPresent;
  final CoverStatus? coverStatus;
  final CalibratorStatus? calibratorStatus;
  final int? brightness;
  final int maxBrightness;

  const CoverCalibratorCapabilitySnapshot({
    required this.coverPresent,
    required this.calibratorPresent,
    required this.maxBrightness,
    this.coverStatus,
    this.calibratorStatus,
    this.brightness,
  });

  Map<String, dynamic> toJson() => {
    'coverPresent': coverPresent,
    'calibratorPresent': calibratorPresent,
    if (coverStatus != null) 'coverState': coverStatus!.name,
    if (calibratorStatus != null) 'calibratorState': calibratorStatus!.name,
    if (brightness != null) 'brightness': brightness,
    'maxBrightness': maxBrightness,
  };

  /// Reads the shape [toJson] writes.
  factory CoverCalibratorCapabilitySnapshot.fromJson(
    Map<dynamic, dynamic> json,
  ) => CoverCalibratorCapabilitySnapshot(
    coverPresent: json['coverPresent'] == true,
    calibratorPresent: json['calibratorPresent'] == true,
    coverStatus: _coverStatusFromWire(json['coverState']),
    calibratorStatus: _calibratorStatusFromWire(json['calibratorState']),
    brightness: (json['brightness'] as num?)?.toInt(),
    maxBrightness: (json['maxBrightness'] as num?)?.toInt() ?? 0,
  );

  /// The host's `GET /api/cover/status` answer.
  factory CoverCalibratorCapabilitySnapshot.fromStatus(
    CoverCalibratorStatusAnswer status,
  ) => CoverCalibratorCapabilitySnapshot(
    coverPresent: status.hasCover,
    calibratorPresent: status.hasCalibrator,
    coverStatus: _coverStatusFromWire(status.coverState),
    calibratorStatus: _calibratorStatusFromWire(status.calibratorState),
    brightness: status.brightness,
    maxBrightness: status.maxBrightness,
  );

  @override
  bool operator ==(Object other) =>
      other is CoverCalibratorCapabilitySnapshot &&
      other.coverPresent == coverPresent &&
      other.calibratorPresent == calibratorPresent &&
      other.coverStatus == coverStatus &&
      other.calibratorStatus == calibratorStatus &&
      other.brightness == brightness &&
      other.maxBrightness == maxBrightness;

  @override
  int get hashCode => Object.hash(
    coverPresent,
    calibratorPresent,
    coverStatus,
    calibratorStatus,
    brightness,
    maxBrightness,
  );
}

/// The newest cover/calibrator reading per device id.
///
/// On the host,
/// [coverCalibratorStatusPollerProvider] keeps this current; on a linked
/// client the `coverCalibrator` runtime channel does.
final liveCoverCalibratorSnapshotsProvider =
    StateProvider<Map<String, CoverCalibratorCapabilitySnapshot>>(
      (ref) => const {},
    );

/// Read [deviceId]'s cover/calibrator now and record it in
/// [liveCoverCalibratorSnapshotsProvider]. Returns the reading, or null when
/// the device could not be read.
Future<CoverCalibratorCapabilitySnapshot?> refreshCoverCalibratorSnapshot(
  ProviderContainer container,
  String deviceId, {
  bool Function()? isStillCurrent,
}) async {
  if (deviceId.isEmpty) return null;
  final fetcher = container.read(coverCalibratorCapabilityFetcherProvider);
  final snapshot = await fetcher(deviceId);
  if (snapshot == null || isStillCurrent?.call() == false) return null;
  final live = container.read(liveCoverCalibratorSnapshotsProvider.notifier);
  if (live.state[deviceId] != snapshot) {
    live.state = {...live.state, deviceId: snapshot};
  }
  return snapshot;
}

/// Host only: re-reads the connected cover/calibrator every
/// [coverCalibratorPollInterval] while one is connected. Nothing native
/// reports a cover or panel change, and a change can come from a linked
/// client's command, so the host has to look.
final coverCalibratorStatusPollerProvider = Provider<void>((ref) {
  Timer? timer;
  var inFlight = false;
  var disposed = false;
  var bindGen = 0;
  void stop() {
    timer?.cancel();
    timer = null;
  }

  ref.onDispose(() {
    disposed = true;
    bindGen++;
    stop();
  });

  void bind() {
    bindGen++;
    final currentGen = bindGen;
    stop();
    if (disposed || !ref.read(backendProvider).hostPlace.rigIsHere) return;
    final state = ref.read(coverCalibratorStateProvider);
    final deviceId = state.deviceId;
    if (deviceId == null ||
        state.connectionState != DeviceConnectionState.connected) {
      return;
    }
    timer = Timer.periodic(coverCalibratorPollInterval, (_) async {
      if (inFlight || disposed || currentGen != bindGen) return;
      inFlight = true;
      try {
        await refreshCoverCalibratorSnapshot(
          ref.container,
          deviceId,
          isStillCurrent: () => !disposed && currentGen == bindGen,
        );
      } on Object {
        // A failed read keeps the last reading; the next tick tries again.
      } finally {
        inFlight = false;
      }
    });
  }

  ref.listen(backendProvider, (_, __) => bind());
  ref.listen(
    coverCalibratorStateProvider.select((s) => (s.deviceId, s.connectionState)),
    (_, __) => bind(),
  );
  bind();
});

const Duration coverCalibratorPollInterval = Duration(seconds: 2);

typedef CoverCalibratorCapabilityFetcher =
    Future<CoverCalibratorCapabilitySnapshot?> Function(String deviceId);

final coverCalibratorCapabilityFetcherProvider =
    hostRoleProvider<CoverCalibratorCapabilityFetcher>(
      here: (ref) => (deviceId) async {
        final caps = await bridge_diag.apiGetCoverCalibratorCapabilities(
          deviceId: deviceId,
        );
        // An unreadable status leaves the states and brightness unknown; the
        // presence flags and the range still describe the device.
        bridge_diag.CoverCalibratorStatus? status;
        try {
          status = await bridge_diag.apiCoverCalibratorGetStatus(
            deviceId: deviceId,
          );
        } catch (error) {
          logSafely(
            ref,
            (logger) => logger.warning(
              'Cover calibrator status read failed for $deviceId: $error',
              source: 'CoverCalibratorCapabilities',
            ),
          );
          status = null;
        }
        return CoverCalibratorCapabilitySnapshot(
          coverPresent: caps.coverPresent,
          calibratorPresent: caps.calibratorPresent,
          coverStatus: _coverStatusFromWire(status?.coverState.name),
          calibratorStatus: _calibratorStatusFromWire(
            status?.calibratorState.name,
          ),
          brightness: status?.brightness,
          maxBrightness: caps.maxBrightness,
        );
      },
      linked: (_, host) =>
          (deviceId) async => CoverCalibratorCapabilitySnapshot.fromStatus(
            await host.devices.getCoverStatus(deviceId),
          ),
    );

final equipmentCoverCalibratorCapabilitiesProvider =
    FutureProvider.family<CoverCalibratorCapabilitySnapshot?, String>((
      ref,
      deviceId,
    ) async {
      if (deviceId.isEmpty) return null;
      final live = ref.watch(
        liveCoverCalibratorSnapshotsProvider.select((m) => m[deviceId]),
      );
      if (live != null) return live;
      final fetcher = ref.watch(coverCalibratorCapabilityFetcherProvider);
      return fetcher(deviceId);
    });

CoverStatus? _coverStatusFromWire(Object? value) => switch (value) {
  'notPresent' => CoverStatus.notPresent,
  'closed' => CoverStatus.closed,
  'moving' => CoverStatus.moving,
  'open' => CoverStatus.open,
  'unknown' => CoverStatus.unknown,
  'error' => CoverStatus.error,
  _ => null,
};

CalibratorStatus? _calibratorStatusFromWire(Object? value) => switch (value) {
  'notPresent' => CalibratorStatus.notPresent,
  'off' => CalibratorStatus.off,
  'notReady' => CalibratorStatus.notReady,
  'ready' => CalibratorStatus.ready,
  'unknown' => CalibratorStatus.unknown,
  'error' => CalibratorStatus.error,
  _ => null,
};

/// Read a single capability flag from an `AsyncValue<T?>` with fail-CLOSED
/// semantics. Returns the value of `extract(caps)` when capabilities are
/// loaded and present; returns `false` when:
///   * The capability query errored (the bridge threw — driver is broken)
///   * The capability query returned null (driver did not report)
///
/// Returns `loadingDefault` (default `false`) while the future is still in
/// flight. UI code that wants "show the control optimistically until we
/// know better" should pass `loadingDefault: true`; UI code that wants the
/// safest possible default (hide the control) should leave it as `false`.
///
/// Fail closed because an offered control that does nothing, or throws a raw
/// driver error, is worse than an absent one: the operator cannot tell it
/// apart from a working control that failed.
bool gateCapability<T>(
  AsyncValue<T?> caps,
  bool Function(T caps) extract, {
  bool loadingDefault = false,
}) {
  return caps.when(
    data: (value) {
      if (value == null) return false;
      return extract(value);
    },
    loading: () => loadingDefault,
    error: (_, __) => false,
  );
}

/// Eagerly subscribes to the per-device state providers and invalidates the
/// matching capability provider whenever a device transitions into the
/// connected state.
///
/// A device that reconnects under the same id may report a different
/// capability set, and the capability provider caches per family key — without
/// the invalidate the UI keeps serving the pre-reconnect answer.
///
/// Eager-init this from app bootstrap (`container.read(...)`) so the
/// listeners attach before the first device connects. The provider lives
/// for the lifetime of the container; disposal of the container closes the
/// subscriptions automatically.
final capabilityRefreshOnConnectProvider = Provider<void>((ref) {
  _listenForConnect<CameraStateSnapshot>(
    ref,
    cameraStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) => ref.invalidate(equipmentCameraCapabilitiesProvider(id)),
  );
  _listenForConnect<MountState>(
    ref,
    mountStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) => ref.invalidate(equipmentMountCapabilitiesProvider(id)),
  );
  _listenForConnect<FocuserState>(
    ref,
    focuserStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) =>
        ref.invalidate(equipmentFocuserCapabilitiesProvider(id)),
  );
  _listenForConnect<FilterWheelState>(
    ref,
    filterWheelStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) =>
        ref.invalidate(equipmentFilterWheelCapabilitiesProvider(id)),
  );
  _listenForConnect<RotatorState>(
    ref,
    rotatorStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) =>
        ref.invalidate(equipmentRotatorCapabilitiesProvider(id)),
  );
  _listenForConnect<DomeState>(
    ref,
    domeStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) => ref.invalidate(equipmentDomeCapabilitiesProvider(id)),
  );
  _listenForConnect<CoverCalibratorState>(
    ref,
    coverCalibratorStateProvider,
    deviceIdOf: (s) => s.deviceId,
    isConnected: (s) => s.connectionState == DeviceConnectionState.connected,
    invalidate: (id) =>
        ref.invalidate(equipmentCoverCalibratorCapabilitiesProvider(id)),
  );
});

void _listenForConnect<T>(
  Ref ref,
  ProviderListenable<T> provider, {
  required String? Function(T) deviceIdOf,
  required bool Function(T) isConnected,
  required void Function(String deviceId) invalidate,
}) {
  ref.listen<T>(provider, (previous, next) {
    // Fire only on the disconnected/connecting → connected EDGE so we don't
    // thrash the cache on every status tick.
    final wasConnected = previous != null && isConnected(previous);
    final nowConnected = isConnected(next);
    if (!wasConnected && nowConnected) {
      final id = deviceIdOf(next);
      if (id != null && id.isNotEmpty) {
        invalidate(id);
      }
    }
  });
}
