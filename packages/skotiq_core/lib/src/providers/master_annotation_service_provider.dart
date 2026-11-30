import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/master_annotation_service.dart';
import 'installed_catalogs_provider.dart';

/// Provider for the [MasterAnnotationService]. Binds the real on-disk catalogs;
/// tests construct the service directly with in-memory cone-search stubs.
final masterAnnotationServiceProvider = Provider<MasterAnnotationService>((
  ref,
) {
  final catalogs = ref.watch(installedCatalogsProvider);
  return MasterAnnotationService(
    dsoSearch: catalogs.searchDsoNearby,
    starSearch: (center, radiusDegrees, {maxMagnitude}) => catalogs.stars
        .getStarsNear(center, radiusDegrees, maxMagnitude: maxMagnitude),
  );
});
