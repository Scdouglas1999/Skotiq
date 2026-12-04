import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/temporal_flat_reference_service.dart';
import 'calibration_backlog_service_provider.dart';
import 'calibration_library_service_providers.dart';
import 'database_provider.dart';

/// Resolved on the imaging host, including when a linked client starts a stack.
final temporalFlatReferenceServiceProvider =
    Provider<TemporalFlatReferenceService>((ref) {
      ref.watch(calibrationLibraryRevisionProvider);
      return TemporalFlatReferenceService(
        ref.watch(databaseProvider),
        ref.watch(calibrationLibraryServiceProvider),
        ref.watch(calibrationBacklogServiceProvider),
      );
    });
