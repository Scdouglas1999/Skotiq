part of '../darkroom_controller.dart';

/// How long the editor waits after the last edit before it renders.
///
/// A parameter drag emits a value per frame; rendering each one would queue
/// renders the operator has already superseded. The wait is short enough that a
/// released slider feels immediate and long enough that a drag produces one
/// render at its end.
const Duration kDarkroomRenderDebounce = Duration(milliseconds: 250);

/// How long the editor waits after the last edit before writing the recipe row.
///
/// Longer than the render debounce: pixels are what the operator is watching,
/// the row is what survives the session.
const Duration kDarkroomSaveDebounce = Duration(milliseconds: 750);

/// How long consecutive edits from one control fold into a single undo step.
///
/// Long enough to span a slider drag's frame-by-frame values and the pauses in
/// typing a number; short enough that two deliberate nudges of the same control
/// stay two undo steps.
const Duration kDarkroomEditCoalesceWindow = Duration(milliseconds: 1200);

/// Longest edge, in pixels, the interactive preview renders at.
///
/// The render is a synchronous descent into the engine, so the preview is
/// deliberately a screen-sized level rather than the master's own: the full
/// resolution belongs to export.
const int kDarkroomPreviewMaxDimension = 1600;

/// Widest parameter range a slider is given.
///
/// Chosen against the registry's own table: it keeps a slider on the ranges an
/// operator nudges (`sampleSpacing` 8–1024, `magLimit` 5–22, `strength` 0–1)
/// and hands a typed field to the ones a slider cannot resolve — `minStars`
/// (8–100 000), the crop rectangle (1–1 000 000) and the stretch's ±1e12 black
/// and white points. See [DarkroomParamSpec.isSliderRanged].
const double kDarkroomSliderMaxSpan = 10000.0;

/// The whole composition account for a draft: the registry's own [notes], plus
/// one `included` line for every step it DID carry that no note already covers.
///
/// The same account the dawn pass records for its own drafts, built here so the
/// two paths store one shape. It is what makes "this stack was drafted" a fact
/// the row carries rather than a guess: a color master's draft can leave
/// nothing out, and without the included lines its account would be empty and
/// indistinguishable from a recipe written by hand.
List<RecipeDraftNote> darkroomComposedAccount(
  List<DarkroomStep> steps,
  List<RecipeDraftNote> notes,
) {
  final account = <RecipeDraftNote>[...notes];
  for (final step in steps) {
    if (account.any((note) => note.opId == step.opId)) continue;
    account.add(
      RecipeDraftNote(
        opId: step.opId,
        outcome: 'included',
        reason: 'measured from this master by Skotiq',
      ),
    );
  }
  return List.unmodifiable(account);
}

/// One draft note as the editor prints it.
///
/// The operation is named the way every step card names it — "Background
/// extract", not `background_extract` — so a note and the stack it is about do
/// not read as two different vocabularies.
String darkroomDraftNoteSentence(RecipeDraftNote note) =>
    '${darkroomOpTitle(note.opId)}: ${note.outcome}: ${note.reason}';

/// What the operator can do about a failure that is about the base master
/// itself, or null when the failure is about something else.
///
/// Every base-master refusal the engine raises quotes the path it was handed —
/// `cannot read`, `is not renderable`, `cannot build a preview pyramid for`,
/// each of them naming the file in single quotes — so a message carrying the
/// recipe's own base-master path in quotes is
/// a failure about the FILE rather than about a step in the stack. That
/// distinction is the whole test: it is read off the message the engine wrote
/// and the path this recipe was opened over, never guessed from the wording of
/// an OS error.
///
/// The two acts named are the only two that recover it, and both are outside
/// this screen — which is why the failure card, whose one control re-runs the
/// render that just failed, cannot carry the answer on its own.
///
/// Returns null for a step failure: re-integrating a night does not fix an
/// operation that refused its parameters, and offering it as the next step
/// would send the operator to rebuild a master that is perfectly fine.
String? darkroomMasterFailureNextStep(String message, String masterPath) {
  if (masterPath.isEmpty || !message.contains("'$masterPath'")) return null;
  return 'The Darkroom only ever reads that file, so nothing here can put it '
      'back: restore the master at that path, or integrate this night again '
      'on its Workbench in Analytics > History.';
}

/// A `.skrecipe` file the operator chose, and what it holds.
@immutable
class DarkroomSidecarPick {
  /// Absolute path of the chosen file, so the import can say what it read.
  final String path;

  /// The file's text, exactly as it was on disk.
  final String text;

  const DarkroomSidecarPick({required this.path, required this.text});
}

/// Choose and read a `.skrecipe` sidecar, as a seam a test can script.
///
/// Both halves are unavailable inside a widget test — the platform file chooser
/// and the read off disk — so they are one overridable function rather than two
/// calls the import path makes directly. Answers null when the operator backed
/// out of the chooser.
typedef DarkroomSidecarReader = Future<DarkroomSidecarPick?> Function();

Future<DarkroomSidecarPick?> _defaultDarkroomSidecarReader(
  PathPicker picker,
) async {
  final file = await picker.openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Skotiq recipe sidecar',
        // 'nsrecipe' keeps sidecars written before the rebrand selectable.
        extensions: ['skrecipe', 'nsrecipe'],
      ),
    ],
    confirmButtonText: 'Import recipe',
  );
  if (file == null) return null;
  // XFile's own read, not `dart:io`: the chooser already handed back a handle,
  // and on the platforms whose chooser returns a content URI rather than a path
  // that handle is the only thing that can be read.
  return DarkroomSidecarPick(path: file.path, text: await file.readAsString());
}

/// Override point for the `.skrecipe` import source (tests script this).
final darkroomSidecarReaderProvider = Provider<DarkroomSidecarReader>(
  (ref) => () => _defaultDarkroomSidecarReader(ref.read(pathPickerProvider)),
);

/// A `.skrecipe` sidecar, read back.
///
/// The sidecar is what an export writes beside its file so the recipe survives
/// outside the database. This is the reader for it: the same document, decoded
/// into the step list the editor edits, plus the provenance the sidecar carries
/// about the pixels it was written over.
@immutable
class DarkroomImportedRecipe {
  /// The steps the sidecar stored, in application order.
  final List<DarkroomStep> steps;

  /// The master the sidecar's export was rendered from, when it named one.
  /// Never used as the imported recipe's base — the import writes a recipe over
  /// the master the operator is looking at — but stated, so an import over a
  /// different master says so.
  final String? masterPath;

  /// The recipe fingerprint the exporting build computed, when it recorded one.
  final String? fingerprint;

  /// The recipe schema version the sidecar declares, when it declares one.
  final int? schemaVersion;

  const DarkroomImportedRecipe({
    required this.steps,
    required this.masterPath,
    required this.fingerprint,
    required this.schemaVersion,
  });

  /// [sidecar]'s steps decoded into the editor's step model.
  ///
  /// Throws [DarkroomRecipeFormatException] when a step is malformed.
  factory DarkroomImportedRecipe.fromSidecar(DarkroomSidecar sidecar) {
    return DarkroomImportedRecipe(
      steps: decodeDarkroomStepList(sidecar.steps),
      masterPath: sidecar.masterPath,
      fingerprint: sidecar.fingerprint,
      schemaVersion: sidecar.schemaVersion,
    );
  }
}

/// Title-case an operation id for the step card: `background_extract` reads
/// "Background extract".
String darkroomOpTitle(String opId) {
  if (opId.isEmpty) return 'Unnamed operation';
  final words = opId.split('_').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return opId;
  final first = words.first;
  final head = '${first[0].toUpperCase()}${first.substring(1)}';
  return [head, ...words.skip(1)].join(' ');
}
