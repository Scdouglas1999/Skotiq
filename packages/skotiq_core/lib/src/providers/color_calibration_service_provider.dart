import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/color_calibration_service.dart';
import 'post_session_seam_provider.dart';
import 'installed_catalogs_provider.dart';

/// Provider for the [ColorCalibrationService]. The star cone search binds the
/// real on-disk HYG catalog; tests override [postSessionSeamProvider] and may
/// construct the service directly with an in-memory [StarConeSearch] stub.
final colorCalibrationServiceProvider = Provider<ColorCalibrationService>((
  ref,
) {
  final catalogs = ref.watch(installedCatalogsProvider);
  return ColorCalibrationService(
    seam: ref.watch(postSessionSeamProvider),
    starSearch: (center, radiusDegrees, {maxMagnitude}) => catalogs.stars
        .getStarsNear(center, radiusDegrees, maxMagnitude: maxMagnitude),
  );
});
