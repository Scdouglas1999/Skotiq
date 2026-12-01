import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/sequence/active_plan_owner.dart';
import '../models/sequence/sequence_models.dart';
import 'backend_provider.dart';
import 'database_provider.dart';
import 'sequence_file_service_provider.dart';
import 'sequence_provider.dart';
import 'sequence_repository_provider.dart';
import '../services/open_plan_service.dart';

/// True once this process has decided what to do with the plan a previous
/// run left open ([restoreOpenPlan]). Nothing is written before that: an
/// editor that is still empty at launch would otherwise erase the plan it is
/// about to get back.
final openPlanRestoreDecidedProvider = StateProvider<bool>((ref) => false);

/// The plan open in the editor as the document to keep, or null when no plan
/// is open.
String? openPlanJson(T Function<T>(ProviderListenable<T>) read) {
  final sequence = read(currentSequenceProvider);
  if (sequence == null) return null;
  return jsonEncode(
    openPlanDocument(
      read(sequenceFileServiceProvider),
      sequence,
      unsaved: read(currentSequenceProvider.notifier).isDirty,
    ),
  );
}

/// Puts back the plan that was open when Skotiq last stopped, when the editor
/// is empty. Returns it, or null when there was nothing to restore.
///
/// A plan that had unsaved changes comes back unsaved. A saved plan comes
/// back as the library holds it now; if it has since been deleted there, the
/// kept copy comes back as an unsaved plan, so it is not lost.
///
/// Call it once per launch on a host, after anything that may load a plan of
/// its own (the checkpoint prompt). The open plan starts being kept only
/// after this has run.
Future<RestoredOpenPlan?> restoreOpenPlan(
  T Function<T>(ProviderListenable<T>) read,
) async {
  if (read(isRemoteModeProvider)) return null;
  try {
    if (read(currentSequenceProvider) != null) return null;
    final kept = await readKeptOpenPlan(
      settings: read(settingsDaoProvider),
      files: read(sequenceFileServiceProvider),
      loadSaved: (id) => read(sequenceRepositoryProvider).loadSequence(id),
    );
    if (kept == null || read(currentSequenceProvider) != null) return null;
    read(
      currentSequenceProvider.notifier,
    ).applyPeerEdit(kept.sequence, dirty: kept.unsaved);
    return kept;
  } finally {
    read(openPlanRestoreDecidedProvider.notifier).state = true;
  }
}

/// Keeps the plan open in the editor in the settings store, saved or not, so
/// a restart (an update, a crash, a reboot of the rig) brings the same plan
/// back. On a host only: a linked client shows the host's plan and follows it
/// again when it reconnects.
final openPlanLifecycleProvider = Provider<void>((ref) {
  if (ref.watch(isRemoteModeProvider)) return;
  String? written;
  Future<void> persist() async {
    if (!ref.read(openPlanRestoreDecidedProvider)) return;
    // A plan the scheduler or a mosaic put in the editor is theirs to bring
    // back; the operator's own plan is what is kept.
    if (ref.read(activePlanOwnerProvider) != ActivePlanOwner.manual) return;
    final document = openPlanJson(ref.read) ?? '';
    if (document == written) return;
    final dao = ref.read(settingsDaoProvider);
    written ??= await dao.getSetting(kOpenPlanKey) ?? '';
    if (document == written) return;
    await dao.setSetting(kOpenPlanKey, document);
    written = document;
  }

  void persistQuietly() => unawaited(persist().catchError((Object _) {}));

  Timer? debounce;
  ref.listen<Sequence?>(currentSequenceProvider, (_, _) {
    debounce?.cancel();
    debounce = Timer(kOpenPlanDebounce, persistQuietly);
  });
  ref.listen<bool>(openPlanRestoreDecidedProvider, (_, decided) {
    if (decided) persistQuietly();
  });
  final timer = Timer.periodic(kOpenPlanInterval, (_) => persistQuietly());
  ref.onDispose(() {
    timer.cancel();
    debounce?.cancel();
  });
});
