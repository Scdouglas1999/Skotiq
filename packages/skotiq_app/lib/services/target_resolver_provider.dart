import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_planetarium/skotiq_planetarium.dart'
    show loadedDsosProvider;

/// The app's [TargetResolver]: the planetarium's loaded catalog, the target
/// library (the host's on a linked client), the installed catalogs' text
/// search ([installedCatalogSearchProvider]) and SIMBAD.
final targetResolverProvider = Provider<TargetResolver>(
  (ref) => TargetResolver(
    loadDsos: () => ref.read(loadedDsosProvider.future),
    searchLibrary: (query) =>
        ref.read(targetLibraryServiceProvider).searchTargets(query),
    searchCatalogs: (query) async {
      final search = ref.listen(
        installedCatalogSearchProvider(query).future,
        (_, __) {},
      );
      try {
        return await search.read();
      } finally {
        search.close();
      }
    },
    online: () => ref.read(sesameNameResolverProvider),
  ),
);
