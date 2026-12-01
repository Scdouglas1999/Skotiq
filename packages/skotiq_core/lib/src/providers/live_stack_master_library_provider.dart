import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'database_provider.dart';
import 'host_role.dart';
import '../services/live_stack_master_saver.dart';
import '../utils/skotiq_data_directory.dart';
import '../services/live_stack_darkroom_promotion.dart';
import '../services/live_stack_master_library.dart';
import '../services/live_stacking_service.dart';
import 'live_stacking_service_provider.dart';

final liveStackMasterLibraryProvider = Provider<LiveStackMasterLibrary>((ref) {
  final stacking = ref.watch(liveStackingServiceProvider);
  return LiveStackMasterLibrary(
    currentResult: stacking.getCurrentResult,
    currentResultForFilter: (filterKey) =>
        stacking.getCurrentResult(filterKey: filterKey),
    saveMaster: (path) => stacking.saveMaster(filePath: path),
    saveMasterForFilter: (filterKey, path) =>
        stacking.saveMaster(filePath: path, filterKey: filterKey),
    writePreview: (path, result) async {
      final stretched = await stretchStackPreviewAsync(
        width: result.width,
        height: result.height,
        data: result.data,
        channels: result.channels,
        maxDimension: 0,
      );
      await bridge.apiSaveRgbaPngFile(
        filePath: path,
        width: stretched.width,
        height: stretched.height,
        rgba: stretched.rgba,
      );
    },
    masters: ref.watch(integratedMastersDaoProvider),
  );
});

final liveStackDarkroomPromoterProvider = Provider<LiveStackDarkroomPromoter>(
  (ref) => LiveStackDarkroomPromoter(
    library: ref.watch(liveStackMasterLibraryProvider),
    recipes: ref.watch(recipesDaoProvider),
  ),
);

/// Saves the live stack where it accumulates: here on the imaging host, on
/// the host for a linked client (which then copies the file to itself).
final liveStackMasterSaverProvider = hostRoleProvider<LiveStackMasterSaver>(
  here: (ref) =>
      LocalLiveStackMasterSaver(ref.watch(liveStackMasterLibraryProvider)),
  linked: (ref, host) => LinkedLiveStackMasterSaver(
    host: host.liveStack,
    render: ref.watch(liveStackMasterLibraryProvider),
  ),
  name: 'liveStackMasterSaverProvider',
);

/// Where the imaging host files a live stack master a linked client asked
/// it to save: `<data>/skotiq_live_masters`.
final liveStackMastersDirProvider = FutureProvider<String>((ref) async {
  final data = await resolveSkotiqDataDirectory().timeout(
    const Duration(seconds: 10),
  );
  return p.join(data.path, 'skotiq_live_masters');
});
