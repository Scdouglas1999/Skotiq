import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/format.dart';

import 'host_role.dart';
import '../models/backend/device_capabilities.dart';
import '../services/disk_space_guard.dart';
import '../services/disk_space_service.dart';
import 'capability_provider.dart';
import 'equipment_provider.dart';
import 'sequence_provider.dart';
import 'settings_provider.dart';
import 'logging_service_provider.dart';
import '../models/capture_folder.dart';
import '../models/disk_space.dart';
import '../utils/logging_service.dart';
import '../models/notification/notification_categories.dart';
import 'notification_router_provider.dart';
import 'safe_rig_service.dart';

/// Host-OS disk-space query backend.
///
/// Production singleton. Tests can override this provider with a fake to
/// avoid shelling out.
final diskSpaceServiceProvider = Provider<DiskSpaceService>((ref) {
  return DiskSpaceService(logger: ref.watch(loggingServiceProvider));
});

/// Combines the disk-space service with projection math and watchdog
/// management. Sequence executor / dashboards reach into this provider for
/// both pre-flight and live monitoring.
final diskSpaceGuardProvider = Provider<DiskSpaceGuardService>((ref) {
  final guard = DiskSpaceGuardService(
    diskService: ref.watch(diskSpaceServiceProvider),
    logger: ref.watch(loggingServiceProvider),
  );
  ref.onDispose(guard.dispose);
  return guard;
});

/// Polls free space on the configured capture directory every 10 seconds.
///
/// Used by the dashboard Storage tile. Returns null if the user has not
/// configured a capture directory yet; propagates [DiskSpaceException]
/// otherwise (we want errors visible in the AsyncValue, not silently swallowed).
final captureDirDiskSpaceProvider = StreamProvider.autoDispose<DiskSpaceInfo?>((
  ref,
) {
  return ref.watch(_captureDiskSamplesProvider)(ref);
});

/// The capture folder is set but is not on the imaging computer: a drive
/// that is not mounted, or a folder removed since. A run refuses to start.
final captureFolderMissingProvider = Provider<bool>((ref) {
  final error = ref.watch(captureDirDiskSpaceProvider).error;
  return error is DiskSpaceException &&
      error.kind == DiskSpaceFailureKind.pathMissing;
});

/// The capture folder setting as a run would find it; null while the settings
/// load and nothing says the folder is missing.
final captureFolderReadinessProvider = Provider<CaptureFolderReadiness?>((ref) {
  final missing = ref.watch(captureFolderMissingProvider);
  final settings = ref.watch(appSettingsProvider).valueOrNull;
  if (settings == null)
    return missing ? CaptureFolderReadiness.notOnHost : null;
  return CaptureFolderReadiness.of(
    settings.imageOutputPath,
    missingOnHost: missing,
  );
});

Stream<T> _cancellablePollStream<T>({
  required Ref ref,
  required Duration interval,
  required Future<T> Function() sample,
}) {
  final controller = StreamController<T>();
  Timer? timer;
  var closed = false;
  var inFlight = false;

  void stop() {
    if (closed) return;
    closed = true;
    timer?.cancel();
    timer = null;
    if (!controller.isClosed) {
      unawaited(controller.close());
    }
  }

  Future<void> tick() async {
    if (closed || inFlight) return;
    inFlight = true;
    try {
      final value = await sample();
      if (!closed && !controller.isClosed) {
        controller.add(value);
      }
    } catch (e, st) {
      if (!closed && !controller.isClosed) {
        controller.addError(e, st);
      }
    } finally {
      inFlight = false;
      if (!closed) {
        timer = Timer(interval, () => unawaited(tick()));
      }
    }
  }

  controller.onListen = () => unawaited(tick());
  controller.onCancel = stop;
  ref.onDispose(stop);
  return controller.stream;
}

/// A sample now and one every 10 s after: of this machine's capture folder,
/// or the one the linked host reports for its own.
final _captureDiskSamplesProvider =
    hostRoleProvider<Stream<DiskSpaceInfo?> Function(Ref ref)>(
      here: (_) => (ref) {
        final controller = StreamController<DiskSpaceInfo?>();
        Timer? timer;
        var closed = false;
        var inFlight = false;

        void stop() {
          if (closed) return;
          closed = true;
          timer?.cancel();
          timer = null;
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        }

        Future<void> run() async {
          try {
            final settings = await ref.watch(appSettingsProvider.future);
            if (closed) return;
            final path = settings.imageOutputPath;
            if (!captureFolderIsSet(path)) {
              if (!controller.isClosed) controller.add(null);
              stop();
              return;
            }
            final guard = ref.watch(diskSpaceGuardProvider);
            Future<void> tick() async {
              if (closed || inFlight) return;
              inFlight = true;
              try {
                final info = await guard.sample(path);
                if (!closed && !controller.isClosed) {
                  controller.add(info);
                }
              } catch (e, st) {
                if (!closed && !controller.isClosed) {
                  controller.addError(e, st);
                }
              } finally {
                inFlight = false;
                if (!closed) {
                  timer = Timer(
                    const Duration(seconds: 10),
                    () => unawaited(tick()),
                  );
                }
              }
            }

            await tick();
          } catch (e, st) {
            if (!closed && !controller.isClosed) {
              controller.addError(e, st);
            }
          }
        }

        controller.onListen = () => unawaited(run());
        controller.onCancel = stop;
        ref.onDispose(stop);
        return controller.stream;
      },
      linked: (_, host) =>
          (ref) => _cancellablePollStream<DiskSpaceInfo?>(
            ref: ref,
            interval: const Duration(seconds: 10),
            sample: host.files.getHostCaptureDiskSpace,
          ),
    );

/// The capture folder's free space as shown ("252 GiB"), or null before the
/// first sample.
///
/// For `captureDirDiskSpaceProvider.select(freeSpaceText)`: the byte count
/// changes with every sample while the shown size rarely does.
String? freeSpaceText(AsyncValue<DiskSpaceInfo?> space) {
  final info = space.valueOrNull;
  return info == null ? null : ByteFormat.size(info.freeBytes);
}

/// Snapshot returned by [sequenceDiskProjectionProvider] holding both the
/// projected byte count and the projection severity. `null` for `projection`
/// means there is no current sequence to project.
class SequenceDiskProjectionSnapshot {
  final DiskSpaceProjection? projection;
  final bool capturePathConfigured;

  const SequenceDiskProjectionSnapshot({
    required this.projection,
    required this.capturePathConfigured,
  });
}

/// Recomputes the disk-space projection for the currently-loaded sequence
/// whenever the sequence, camera capabilities, or capture path change.
///
/// Listeners (pre-flight dialog, Storage tile) subscribe via Riverpod's
/// usual `watch`. Recomputation is async because the disk query is async.
final sequenceDiskProjectionProvider =
    FutureProvider.autoDispose<SequenceDiskProjectionSnapshot>((ref) async {
      final sequence = ref.watch(currentSequenceProvider);
      final settings = await ref.watch(appSettingsProvider.future);
      final path = settings.imageOutputPath;
      if (!captureFolderIsSet(path)) {
        return const SequenceDiskProjectionSnapshot(
          projection: null,
          capturePathConfigured: false,
        );
      }
      if (sequence == null) {
        return const SequenceDiskProjectionSnapshot(
          projection: null,
          capturePathConfigured: true,
        );
      }

      // Look up camera capabilities from the connected camera (if any). Without
      // capabilities the projection still runs but the severity is "info"
      // (size unknown). The guard takes a nullable.
      // The capture folder's free-space sample is the disk. A linked client
      // must not `df` the host's path. The host, which has no remote sample,
      // still queries.
      final sample = ref.watch(captureDirDiskSpaceProvider).valueOrNull;
      final linked = ref.watch(remoteHostProvider) != null;
      final usable = sample != null && diskSampleCoversPath(sample, path)
          ? sample
          : null;
      if (linked && usable == null) {
        return const SequenceDiskProjectionSnapshot(
          projection: null,
          capturePathConfigured: true,
        );
      }
      final cameraId =
          ref.watch(cameraStateProvider.select((c) => c.deviceId)) ?? '';
      CameraCapabilities? capabilities;
      if (cameraId.isNotEmpty) {
        capabilities = await ref.watch(
          cameraCapabilitiesProvider(cameraId).future,
        );
      }

      final guard = ref.watch(diskSpaceGuardProvider);
      final projection = await guard.projectSequence(
        capturePath: path,
        sequence: sequence,
        capabilities: capabilities,
        diskSpace: usable,
      );
      return SequenceDiskProjectionSnapshot(
        projection: projection,
        capturePathConfigured: true,
      );
    });

/// Synchronous helper that callers can use to obtain a projection on demand
/// from inside a non-Riverpod context (e.g. the pre-flight dialog's
/// async validator). Equivalent to manually composing the providers above,
/// but useful where the caller already has a `Ref`.
Future<DiskSpaceProjection?> projectCurrentSequence(Ref ref) async {
  final sequence = ref.read(currentSequenceProvider);
  if (sequence == null) return null;
  final settings = await ref.read(appSettingsProvider.future);
  final path = settings.imageOutputPath;
  if (!captureFolderIsSet(path)) return null;

  final cameraState = ref.read(cameraStateProvider);
  final cameraId = cameraState.deviceId ?? '';
  CameraCapabilities? capabilities;
  if (cameraId.isNotEmpty) {
    capabilities = await ref.read(cameraCapabilitiesProvider(cameraId).future);
  }
  final sample = ref.read(captureDirDiskSpaceProvider).valueOrNull;
  final host = ref.read(remoteHostProvider);
  var usable = sample != null && diskSampleCoversPath(sample, path)
      ? sample
      : null;
  if (host != null && usable == null) {
    // No sample for this folder yet: ask the host now, so a folder it does
    // not have is reported (the query throws) instead of skipped.
    final fresh = await host.files.getHostCaptureDiskSpace();
    if (fresh == null || !diskSampleCoversPath(fresh, path)) return null;
    usable = fresh;
  }
  final guard = ref.read(diskSpaceGuardProvider);
  return guard.projectSequence(
    capturePath: path,
    sequence: sequence,
    capabilities: capabilities,
    diskSpace: usable,
  );
}

/// Whether [sample] is the volume that holds [capturePath].
///
/// A Windows sample reports the drive root. A sample for another path is
/// not this capture folder's free space.
bool diskSampleCoversPath(DiskSpaceInfo sample, String capturePath) {
  String norm(String value) => value.replaceAll('\\', '/').toLowerCase();
  final have = norm(sample.path);
  final want = norm(capturePath);
  if (have.isEmpty || want.isEmpty) return false;
  if (have == want) return true;
  final root = have.endsWith('/') ? have : '$have/';
  return want.startsWith(root);
}

/// What a run does with a disk-space event: below the warning threshold log
/// and tell the operator; below the abort threshold also pause and park
/// through SafeRig, because an unattended low-disk run will not recover and a
/// merely paused mount keeps tracking toward the pier.
class DiskSpaceRunReaction {
  DiskSpaceRunReaction({
    required Future<void> Function(String reason) safeTheRig,
    required void Function(String message) notifyDiskLow,
    required LoggingService Function() logger,
  }) : _safeTheRig = safeTheRig,
       _notifyDiskLow = notifyDiskLow,
       _logger = logger;

  final Future<void> Function(String reason) _safeTheRig;
  final void Function(String message) _notifyDiskLow;
  final LoggingService Function() _logger;

  Future<void> call(DiskSpaceWatchdogEvent event) async {
    _logger().warning(
      '[disk-watchdog] ${event.message}',
      source: 'SequenceExecutor',
    );
    // A reading, not a failed query. The guard tells each threshold once
    // until the space comes back.
    if (event.snapshot.totalBytes > 0) _notifyDiskLow(event.message);
    if (event.severity != DiskSpaceSeverity.blocking) return;
    try {
      await _safeTheRig('Disk space critically low: ${event.message}');
    } catch (e, stack) {
      // SafeRig throws on partial failure; the watchdog keeps running.
      _logger().error(
        'Failed to safe the rig on disk-space abort: $e\n$stack',
        source: 'SequenceExecutor',
      );
    }
  }
}

/// The run reaction for a run this process's executor did not start its own
/// watch for (a run loaded and started over the API).
final diskSpaceRunReactionProvider = Provider<DiskSpaceRunReaction>((ref) {
  return DiskSpaceRunReaction(
    safeTheRig: (reason) async {
      await ref
          .read(safeRigServiceProvider)
          .safeTheRig(reason: reason, park: true);
    },
    notifyDiskLow: (message) => ref.read(notificationRouterProvider).route(
      NotificationCategory.diskSpaceLow,
      {'disk.message': message},
      severity: NotificationCategory.diskSpaceLow.defaultSeverity,
    ),
    logger: () => ref.read(loggingServiceProvider),
  );
});
