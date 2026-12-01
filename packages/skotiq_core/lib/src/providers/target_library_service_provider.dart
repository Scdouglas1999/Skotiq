import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'async_scope.dart';
import 'backend_provider.dart';
import 'database_provider.dart';
import 'host_role.dart';
import 'logging_service_provider.dart';
import '../services/target_library_service.dart';

final targetLibraryServiceProvider = Provider<TargetLibraryService>((ref) {
  ref.watch(backendProvider);
  return TargetLibraryService(
    host: ref.providerBackendScope(),
    library:
        ref.watch(remoteHostProvider)?.records ?? ref.watch(targetsDaoProvider),
    logger: () => ref.read(loggingServiceProvider),
    onLibraryChanged: () {
      ref.invalidate(allDbTargetsProvider);
      ref.invalidate(favoriteDbTargetsProvider);
    },
  );
});
