/// The durable non-destructive recipe record — an ordered, parameterized
/// operation stack replayed over a linear master light.
///
/// A [DarkroomRecipe] maps 1:1 to a row of the `recipes` table (see
/// `database/schema/darkroom.drift`) and is read/written through [RecipesDao].
///
/// Naming: `IntegrationSettings` is already called a "recipe" by the A/B
/// compare panel and the preview-integrate path. That is a DATA-half settings
/// bundle; this is the INTERPRETATION-half op stack, so the type carries the
/// `Darkroom` prefix and the two never share a name.
library;

import 'dart:convert';

/// Wire schema version of the recipe envelope this build writes. It matches
/// the recipe engine's `RECIPE_SCHEMA_VERSION`; an envelope at any other
/// version is refused by the engine rather than reinterpreted.
const int recipeSchemaVersion = 1;

/// The recipe envelope the Darkroom engine's entry points take: [steps] (each
/// step's JSON) over the master at [baseMasterRef], named [id].
///
/// `recipes.steps_json` stores the step array alone and the schema version
/// has its own column, so the envelope is built for every call rather than
/// stored twice.
String encodeRecipeEnvelope({
  required String id,
  required String baseMasterRef,
  required RecipeAuthor author,
  required List<Object?> steps,
}) => jsonEncode({
  'id': id,
  'schemaVersion': recipeSchemaVersion,
  'baseMasterRef': baseMasterRef,
  'createdBy': author.wire,
  'steps': steps,
});

/// Who authored a [DarkroomRecipe].
///
/// Stored as the lowercase wire string in `recipes.created_by`, constrained by
/// a `CHECK` on the column so an unknown value cannot be written by this app.
enum RecipeAuthor {
  /// The dawn autopilot generated this recipe's first draft.
  autopilot,

  /// A human wrote or edited this recipe in the Darkroom editor.
  user;

  /// The lowercase wire string stored in the DB.
  String get wire => name;

  /// Parse a stored author string.
  ///
  /// Throws [DarkroomWireFormatException] on any value this app could not have
  /// written. The column carries a `CHECK` constraint, so an unrecognized value
  /// is storage corruption, not an older format — reporting it beats defaulting
  /// to `autopilot` and attributing a human's edits to the machine.
  static RecipeAuthor fromWire(String? value) {
    switch (value) {
      case 'autopilot':
        return RecipeAuthor.autopilot;
      case 'user':
        return RecipeAuthor.user;
      default:
        throw DarkroomWireFormatException('recipes.created_by', value);
    }
  }
}

/// A stored enum column holds a value outside its `CHECK` constraint.
class DarkroomWireFormatException implements Exception {
  /// `table.column` the unreadable value came from.
  final String column;

  /// The value as stored.
  final String? value;

  const DarkroomWireFormatException(this.column, this.value);

  @override
  String toString() =>
      'Unreadable $column value ${value == null ? '<null>' : '"$value"'}; '
      'the column is CHECK-constrained, so this row is corrupt.';
}

/// One line of a draft's own account of how it was composed: what the operation
/// registry decided about one operation, and why.
///
/// A draft's whole composition account: [notes], plus one `included` line for
/// every operation in [carriedOpIds] that no note other than an `omitted` one
/// already explains. A step the draft carries after an omission (a stretch
/// skipped at one point and measured at another) is still included.
///
/// The one rule the dawn pass and the Darkroom editor build their accounts by.
List<RecipeDraftNote> draftAccountWithIncluded(
  Iterable<String> carriedOpIds,
  List<RecipeDraftNote> notes,
) {
  final account = <RecipeDraftNote>[...notes];
  for (final opId in carriedOpIds) {
    if (account.any((n) => n.opId == opId && n.outcome != 'omitted')) continue;
    account.add(
      RecipeDraftNote(
        opId: opId,
        outcome: 'included',
        reason: 'measured from this master by Skotiq',
      ),
    );
  }
  return account;
}

/// The same three fields the dawn pass writes into its night report, stored in
/// `recipes.draft_notes_json` so the account survives the pass that made it.
/// The reasons an operation was left OUT are the part of a draft the step list
/// cannot carry — there is no card for a step that is not there — and they are
/// what turns "this mono master got no color calibration" into a sentence.
class RecipeDraftNote {
  /// The operation the note is about, as the registry names it (`stretch`).
  final String opId;

  /// What the composition did with it: `included`, `retried`, `remeasured`, or
  /// `omitted`. Stored as written rather than parsed into an enum: the
  /// vocabulary belongs to the composing pass, and a word this build does not
  /// model is still a word the operator can read.
  final String outcome;

  /// Why, in the words the report and the editor both print.
  final String reason;

  const RecipeDraftNote({
    required this.opId,
    required this.outcome,
    required this.reason,
  });

  Map<String, dynamic> toJson() => {
    'opId': opId,
    'outcome': outcome,
    'reason': reason,
  };

  /// Read one stored note.
  ///
  /// Throws [DarkroomWireFormatException] rather than filling a missing field
  /// in: a note whose operation or reason is gone explains nothing, and an
  /// invented one would attribute a decision the composing pass never recorded.
  static RecipeDraftNote fromJson(Object? raw) {
    if (raw is! Map) {
      throw DarkroomWireFormatException(
        'recipes.draft_notes_json',
        raw?.toString(),
      );
    }
    final opId = raw['opId'];
    final outcome = raw['outcome'];
    final reason = raw['reason'];
    if (opId is! String || outcome is! String || reason is! String) {
      throw DarkroomWireFormatException(
        'recipes.draft_notes_json',
        raw.toString(),
      );
    }
    return RecipeDraftNote(opId: opId, outcome: outcome, reason: reason);
  }

  @override
  String toString() => '$opId: $outcome: $reason';
}

/// A branch field combination that cannot describe a real branch.
class RecipeBranchException implements Exception {
  final String message;

  const RecipeBranchException(this.message);

  @override
  String toString() => 'Invalid recipe branch: $message';
}

/// One recipe: the ordered op stack applied to one linear master.
///
/// A branch is a row pointing at [parentRecipeId] with the [divergenceIndex]
/// at which its steps stop matching the parent's. Both are null for a root
/// recipe and both are set for a branch; either alone is a
/// [RecipeBranchException].
class DarkroomRecipe {
  /// DB primary key (`recipes.id`). Null for an unsaved record.
  final int? id;

  /// The `targets.id` this recipe's master was integrated for, or null. The
  /// same target identity `integrated_masters.target_id` uses. `ON DELETE SET
  /// NULL` — a recipe outlives the target row it was framed from.
  final int? targetId;

  /// The `imaging_sessions.id` the dawn run read from
  /// `SequenceTerminalRunResult.dbSessionId`, or null for a recipe created
  /// outside a session (an imported or hand-opened master). `ON DELETE SET
  /// NULL`.
  final int? sessionId;

  /// The `integrated_masters.id` of the linear master this recipe renders, or
  /// null when the master was opened by path without a library row. `ON DELETE
  /// SET NULL`.
  final int? masterId;

  /// Absolute path of the linear master FITS this recipe replays over. The
  /// authoritative base reference: [masterId] may be null or may have been
  /// cleared by a target delete, but the pixels are addressed by path.
  final String baseMasterPath;

  /// Operator-facing branch label, e.g. `Draft` or `Warmer stars`.
  final String name;

  /// The serialized op stack: a JSON array of `{op_id, version, params,
  /// enabled}` objects, in replay order. Opaque here — the Rust recipe engine
  /// owns the op vocabulary and its validation.
  final String stepsJson;

  final RecipeAuthor createdBy;

  /// The `recipes.id` this recipe branched from, or null for a root recipe.
  /// `ON DELETE RESTRICT`: a parent with children cannot be deleted out from
  /// under them (see [RecipesDao.deleteRecipe]).
  final int? parentRecipeId;

  /// The index into the PARENT's step list at which this branch diverges: steps
  /// `[0, divergenceIndex)` are shared with the parent. Null exactly when
  /// [parentRecipeId] is null.
  final int? divergenceIndex;

  /// Version of the `steps_json` format, NOT the database schema version. Op
  /// versions live per-step inside `steps_json`; this covers the envelope
  /// around them.
  final int schemaVersion;

  /// When the recipe row was created (UTC).
  final DateTime createdAt;

  /// When the recipe row was last updated (UTC).
  final DateTime updatedAt;

  const DarkroomRecipe({
    this.id,
    this.targetId,
    this.sessionId,
    this.masterId,
    required this.baseMasterPath,
    required this.name,
    required this.stepsJson,
    required this.createdBy,
    this.parentRecipeId,
    this.divergenceIndex,
    required this.schemaVersion,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isBranch => parentRecipeId != null;

  DarkroomRecipe copyWith({
    int? id,
    int? targetId,
    int? sessionId,
    int? masterId,
    String? baseMasterPath,
    String? name,
    String? stepsJson,
    RecipeAuthor? createdBy,
    int? parentRecipeId,
    int? divergenceIndex,
    int? schemaVersion,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return DarkroomRecipe(
      id: id ?? this.id,
      targetId: targetId ?? this.targetId,
      sessionId: sessionId ?? this.sessionId,
      masterId: masterId ?? this.masterId,
      baseMasterPath: baseMasterPath ?? this.baseMasterPath,
      name: name ?? this.name,
      stepsJson: stepsJson ?? this.stepsJson,
      createdBy: createdBy ?? this.createdBy,
      parentRecipeId: parentRecipeId ?? this.parentRecipeId,
      divergenceIndex: divergenceIndex ?? this.divergenceIndex,
      schemaVersion: schemaVersion ?? this.schemaVersion,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  String toString() =>
      'DarkroomRecipe(id=$id, name=$name, by=${createdBy.wire}, '
      'parent=$parentRecipeId, divergeAt=$divergenceIndex)';
}
