import 'dart:async';
import 'dart:convert';

import '../database/daos/settings_dao.dart';
import '../models/sequence/active_plan_owner.dart';
import '../models/sequence/sequence_models.dart';
import 'sequence_file_service.dart';

/// Settings key holding the plan open in the editor: its document, the saved
/// plan it belongs to, and whether it has unsaved changes.
const String kOpenPlanKey = 'editor.open_plan';

/// Where builds before the open plan was kept wrote an unsaved plan. Read
/// once at restore, then cleared.
const String kLegacyEditorDraftKey = 'editor.unsaved_draft';

/// How often the open plan is compared with what was last written. Edits are
/// also written shortly after they are made; this catches what changes
/// without an edit (a save clears the unsaved flag).
const Duration kOpenPlanInterval = Duration(seconds: 10);

/// How long after an edit the open plan is written.
const Duration kOpenPlanDebounce = Duration(seconds: 1);

/// The document of an open plan: what `/api/sequencer/editor-sequence`, the
/// open-plan channel and the kept plan all carry. [owner] is left out of the
/// kept plan, which is always the operator's.
Map<String, dynamic> openPlanDocument(
  SequenceFileService files,
  Sequence sequence, {
  required bool unsaved,
  ActivePlanOwner? owner,
}) => {
  'sequence': files.sequenceToMap(sequence),
  if (sequence.databaseId != null) 'databaseId': sequence.databaseId,
  'isDirty': unsaved,
  if (owner != null) 'activePlanOwner': owner.wireValue,
};

/// A plan put back in the editor.
typedef RestoredOpenPlan = ({Sequence sequence, bool unsaved});

/// The plan kept in [settings] as the editor's open plan, ready to put back,
/// or null when none is kept. A plan kept by builds before the open plan is
/// read once and cleared. A saved plan is [loadSaved] from the library.
Future<RestoredOpenPlan?> readKeptOpenPlan({
  required SettingsDao settings,
  required SequenceFileService files,
  required Future<Sequence?> Function(int id) loadSaved,
}) => _keptPlan(settings, files, loadSaved);

Future<RestoredOpenPlan?> _keptPlan(
  SettingsDao dao,
  SequenceFileService files,
  Future<Sequence?> Function(int id) loadSaved,
) async {
  final raw = await dao.getSetting(kOpenPlanKey);
  if (raw == null || raw.isEmpty) {
    final legacy = await dao.getSetting(kLegacyEditorDraftKey);
    if (legacy == null || legacy.isEmpty) return null;
    await dao.setSetting(kLegacyEditorDraftKey, '');
    try {
      return (
        sequence: files.parseFromMap(
          jsonDecode(legacy) as Map<String, dynamic>,
        ),
        unsaved: true,
      );
    } catch (_) {
      return null;
    }
  }

  final Sequence kept;
  final bool unsaved;
  final int? databaseId;
  try {
    final document = jsonDecode(raw) as Map<String, dynamic>;
    databaseId = document['databaseId'] as int?;
    unsaved = document['isDirty'] as bool? ?? false;
    kept = files
        .parseFromMap(Map<String, dynamic>.from(document['sequence'] as Map))
        .copyWith(databaseId: databaseId);
  } catch (_) {
    // A document that no longer reads is dropped rather than tried forever.
    await dao.setSetting(kOpenPlanKey, '');
    return null;
  }
  // A plan never saved comes back as it was kept: a new plan nobody has
  // touched has nothing unsaved.
  if (unsaved || databaseId == null) {
    return (sequence: kept, unsaved: unsaved);
  }

  final Sequence? saved;
  try {
    saved = await loadSaved(databaseId);
  } catch (_) {
    return (sequence: kept, unsaved: false);
  }
  if (saved != null) return (sequence: saved, unsaved: false);
  // Deleted from the library since: what was open is all that is left of it.
  return (sequence: kept.copyWith(databaseId: null), unsaved: true);
}
