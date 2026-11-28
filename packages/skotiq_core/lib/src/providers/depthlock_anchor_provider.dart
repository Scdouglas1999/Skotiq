import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' show PlateSolveResult;

import '../backend/roles/host_data/depthlock_anchor.dart';
import '../backend/roles/imaging_backend.dart' show ScratchFrameRecords;
import '../services/depthlock_anchor_service.dart';
import '../utils/skotiq_data_directory.dart'
    show resolveSkotiqDepthLockReferencesDirectory;
import 'backend_provider.dart' show backendProvider;
import 'calibration_library_service_providers.dart';
import 'database_provider.dart';
import 'depthlock_provider.dart';
import 'current_frame_analysis_provider.dart' show mountPointingHintProvider;
import 'host_role.dart';
import 'plate_solve_service_provider.dart';

/// Plate-solves a frame the host is anchoring a region on, hinted by where
/// the mount points. It waits behind a solve already running rather than
/// refusing, and the plate-solve service keeps the result on the frame's row.
final depthLockFrameSolverProvider =
    Provider<Future<PlateSolveResult?> Function(String path)>((ref) {
      return (path) {
        final (hintRa, hintDec) = ref.read(mountPointingHintProvider);
        return ref
            .read(plateSolveServiceProvider)
            .solveForAnnotation(
              imagePath: path,
              isCurrent: () => true,
              hintRaHours: hintRa,
              hintDecDegrees: hintDec,
            );
      };
    });

/// Where the copies of live-view frames DepthLock goals are anchored on are
/// kept.
final depthLockReferencesFolderProvider =
    Provider<Future<Directory> Function()>(
      (ref) => resolveSkotiqDepthLockReferencesDirectory,
    );

/// The capture start of the frame this host last saved at a live-view path,
/// by its own record (the file's `DATE-OBS` is the camera's clock, not the
/// instant a client shows the frame by). Null where this process records
/// none.
final depthLockFrameStartReaderProvider =
    Provider<Future<DateTime?> Function(String path)>((ref) {
      return (path) async => switch (ref.read(backendProvider)) {
        final ScratchFrameRecords records => records.scratchFrameAt(path),
        _ => null,
      };
    });

/// Where a region marked on a frame is anchored: always on the imaging host,
/// which holds the frame, its plate solve and the calibration library.
final depthLockAnchorProvider = hostRoleProvider<DepthLockAnchor>(
  here: (ref) => LocalDepthLockAnchor(
    backend: () => ref.read(depthLockBackendProvider),
    images: () => ref.read(imagesDaoProvider),
    calibrationLibrary: () => ref.read(calibrationLibraryProvider),
    solveFrame: (path) => ref.read(depthLockFrameSolverProvider)(path),
    frameStart: (path) => ref.read(depthLockFrameStartReaderProvider)(path),
    referencesFolder: () => ref.read(depthLockReferencesFolderProvider)(),
    activeProfileId: () async {
      try {
        final profile = await ref
            .read(activeProfileProvider.future)
            .timeout(const Duration(seconds: 5));
        return profile?.id;
      } on TimeoutException {
        return null;
      }
    },
  ),
  linked: (ref, host) => host.depthLockAnchor,
);
