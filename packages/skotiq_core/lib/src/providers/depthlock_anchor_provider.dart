import 'dart:async';

import '../backend/roles/host_data/depthlock_anchor.dart';
import '../services/depthlock_anchor_service.dart';
import 'calibration_library_service_providers.dart';
import 'database_provider.dart';
import 'depthlock_provider.dart';
import 'host_role.dart';

/// Where a region marked on a frame is anchored: always on the imaging host,
/// which holds the frame, its plate solve and the calibration library.
final depthLockAnchorProvider = hostRoleProvider<DepthLockAnchor>(
  here: (ref) => LocalDepthLockAnchor(
    backend: () => ref.read(depthLockBackendProvider),
    images: () => ref.read(imagesDaoProvider),
    calibrationLibrary: () => ref.read(calibrationLibraryProvider),
    activeProfileId: () async {
      try {
        final profile = await ref
            .read(activeProfileProvider.future)
            .timeout(const Duration(seconds: 5));
        return profile?.id.toString() ?? '';
      } on TimeoutException {
        return '';
      }
    },
  ),
  linked: (ref, host) => host.depthLockAnchor,
);
