import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../imaging/widgets/live_stack/live_stack_darkroom_provider.dart';
import 'edit/darkroom_image_library.dart';

/// Open in Darkroom: persist the active live stack for [filterKey] as a
/// Darkroom master, keeping the operator's live Darkroom edit as a recipe, and
/// return the IDs needed to navigate straight to `/darkroom`.
Future<LiveStackDarkroomPromotion> promoteLiveStackToDarkroom({
  required WidgetRef ref,
  required String filterKey,
}) async {
  final darkroomState = ref.read(liveStackDarkroomProvider);
  final catalog = ref.read(liveStackDarkroomProvider.notifier).catalog;
  final settings = darkroomState.settingsFor(filterKey);
  final sessionState = ref.read(sessionStateProvider);
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final promoted = await ref.read(liveStackDarkroomPromoterProvider).promote(
        stack: ref.read(liveStackingProvider),
        filterKey: filterKey,
        targetName: sessionState.targetName,
        sessionId: sessionState.dbSessionId,
        recipeSteps: darkroomState.enabled && settings.hasAnyActiveStep
            ? ({required bool isColor}) =>
                settings.toRecipeSteps(isColor: isColor, catalog: catalog)
            : null,
      );
  container.invalidate(darkroomImageLibraryProvider);
  return promoted;
}
