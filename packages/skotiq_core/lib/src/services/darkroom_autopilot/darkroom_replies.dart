// The Darkroom engine's and the master builder's JSON replies, read in one
// place. Their keys are the native side's (processing/src/darkroom/
// entrypoints.rs, schema.rs, export.rs, post_session/multi_night.rs); the
// samples in test_fixtures/ffi_replies/ are written from those replies by Rust
// tests and read by test/services/darkroom_replies_fixture_test.dart and the
// app's darkroom_reply_fixture_test.dart.

import 'package:meta/meta.dart';

import '../../models/darkroom/darkroom_catalog.dart';
import '../../models/darkroom/recipe.dart';
import '../../models/darkroom/recipe_sidecar.dart';
import '../../models/darkroom/recipe_step.dart';

typedef _DraftNoteReply = ({String opId, String? outcome, String? reason});

/// The first-draft recipe a `registry` reply carries for a master.
class DarkroomRegistryDraft {
  const DarkroomRegistryDraft._({
    required this.recipe,
    required this.steps,
    required this.stepOrder,
    required List<_DraftNoteReply> notes,
  }) : _notes = notes;

  /// The reply's `draft`, or null when it carries none (a registry asked
  /// without a master).
  static DarkroomRegistryDraft? of(Map<String, dynamic> reply) {
    final draft = reply['draft'];
    if (draft is! Map<String, dynamic>) return null;
    final recipe = draft['recipe'];
    final steps = recipe is Map<String, dynamic> ? recipe['steps'] : null;
    return DarkroomRegistryDraft._(
      recipe: recipe is Map<String, dynamic> ? recipe : null,
      steps: steps is List ? steps : null,
      stepOrder: switch (draft['stepOrder']) {
        final List order => List.unmodifiable(order.whereType<String>()),
        _ => const [],
      },
      notes: _notesOf(draft['notes']),
    );
  }

  /// The drafted recipe, or null when the draft names none.
  final Map<String, dynamic>? recipe;

  /// The recipe's steps as the engine wrote them, or null when the recipe
  /// carries no step list.
  final List<Object?>? steps;

  /// The order the engine writes a draft's operations in (`stepOrder`), by op
  /// id; empty when the reply states none.
  final List<String> stepOrder;

  final List<_DraftNoteReply> _notes;

  /// The notes in the order the engine wrote them; entries without an
  /// operation id are left out. A note that states no outcome reads as
  /// `omitted`, and one that states no reason carries [unstatedReason].
  List<RecipeDraftNote> notes({required String unstatedReason}) => [
    for (final note in _notes)
      RecipeDraftNote(
        opId: note.opId,
        outcome: note.outcome ?? 'omitted',
        reason: note.reason != null && note.reason!.isNotEmpty
            ? note.reason!
            : unstatedReason,
      ),
  ];

  /// The parameters of the draft's first step running [opId], or null when
  /// it has no such step.
  Map<String, dynamic>? paramsOf(String opId) {
    for (final step in steps ?? const <Object?>[]) {
      if (step is Map && step['opId'] == opId) {
        final params = step['params'];
        return params is Map<String, dynamic> ? params : null;
      }
    }
    return null;
  }

  static List<_DraftNoteReply> _notesOf(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map<String, dynamic> && entry['opId'] is String)
          (
            opId: entry['opId'] as String,
            outcome: entry['outcome'] is String
                ? entry['outcome'] as String
                : null,
            reason: entry['reason'] is String
                ? entry['reason'] as String
                : null,
          ),
    ];
  }
}

/// One file a `renderExport` wrote.
class DarkroomExportOutput {
  const DarkroomExportOutput({
    this.format,
    this.path,
    this.bytes,
    this.width,
    this.height,
    this.clampedSamples,
    this.quality,
  });

  factory DarkroomExportOutput.fromJson(Map<String, dynamic> json) =>
      DarkroomExportOutput(
        format: json['format'] is String ? json['format'] as String : null,
        path: json['path'] is String ? json['path'] as String : null,
        bytes: json['bytes'] is int ? json['bytes'] as int : null,
        width: json['width'] is int ? json['width'] as int : null,
        height: json['height'] is int ? json['height'] as int : null,
        clampedSamples: json['clampedSamples'] is int
            ? json['clampedSamples'] as int
            : null,
        quality: json['quality'] is int ? json['quality'] as int : null,
      );

  final String? format;
  final String? path;
  final int? bytes;
  final int? width;
  final int? height;
  final int? clampedSamples;

  /// JPEG quality; null for the other formats.
  final int? quality;
}

/// What a `renderExport` reply says it wrote.
class DarkroomExportReply {
  const DarkroomExportReply({
    required this.outputs,
    this.sidecarPath,
    this.sidecarSkippedReason,
    this.sourceDomain,
    required this.screenTransferApplied,
    this.recipeFingerprint,
  });

  factory DarkroomExportReply.fromJson(Map<String, dynamic> json) {
    final outputs = json['outputs'];
    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    return DarkroomExportReply(
      outputs: [
        if (outputs is List)
          for (final entry in outputs)
            if (entry is Map<String, dynamic>)
              DarkroomExportOutput.fromJson(entry),
      ],
      sidecarPath: text('sidecarPath'),
      sidecarSkippedReason: text('sidecarSkippedReason'),
      sourceDomain: text('sourceDomain'),
      screenTransferApplied: json['screenTransfer'] != null,
      recipeFingerprint: text('recipeFingerprint'),
    );
  }

  final List<DarkroomExportOutput> outputs;

  /// Where the recipe sidecar was written, when it was.
  final String? sidecarPath;

  /// Why no sidecar was written, when none was.
  final String? sidecarSkippedReason;

  /// `linear` or `stretched`: the pixels the export started from.
  final String? sourceDomain;

  /// Whether the engine's auto stretch was applied to the 8/16-bit files.
  final bool screenTransferApplied;
  final String? recipeFingerprint;
}

/// One filter of a master build: the builder's reply for it (or the brief the
/// build job keeps of it), or the failure the build recorded instead.
class DarkroomFilterBuild {
  const DarkroomFilterBuild({
    required this.filter,
    this.error,
    this.frameCount,
    this.totalIntegrationSec,
    this.skippedCount,
  });

  factory DarkroomFilterBuild.fromJson(Map<dynamic, dynamic> json) {
    final frames = json['frameCount'];
    final seconds = json['totalIntegrationSec'];
    return DarkroomFilterBuild(
      filter: '${json['filter']}',
      error: json['error'],
      frameCount: frames is num ? frames.toInt() : null,
      totalIntegrationSec: seconds is num ? seconds.toDouble() : null,
      skippedCount: switch ((json['skipped'], json['skippedCount'])) {
        (final List list, _) => list.length,
        (_, final num count) => count.toInt(),
        _ => null,
      },
    );
  }

  final String filter;

  /// Why the filter was not built; null for a built one.
  final Object? error;
  final int? frameCount;
  final double? totalIntegrationSec;

  /// How many subs the build left out: the reply's list of them, or the count
  /// the brief a saved job keeps. Null when the record does not say (a job
  /// saved before the brief kept the count).
  final int? skippedCount;
}

/// A `deliverUniform` reply (and the `delivery.json` receipt a build keeps of
/// it): the per-filter masters cropped to one frame, and the composites.
///
/// A view over the map: each value is read, and checked, when asked for, so
/// a build that registers its masters one by one fails where it did before.
extension type DarkroomUniformDelivery(Map<String, dynamic> json) {
  /// The [index]th delivered master, in the order of the masters the build
  /// sent.
  DarkroomDeliveredMaster master(int index) =>
      DarkroomDeliveredMaster((json['masters'] as List)[index] as Map);

  /// The filters of [masters], in order.
  List<Object?> get filters => [
    for (final m in json['masters'] as List) (m as Map)['filter'],
  ];

  int get width => json['width'] as int;
  int get height => json['height'] as int;

  /// The RGB and LRGB composites, or null when none was made.
  Map<dynamic, dynamic>? get composites => switch (json['composites']) {
    final Map composites => composites,
    _ => null,
  };

  /// The filters (as the build sent them) of the masters the [kind]
  /// composite (`rgb` or `lrgb`) combines, or null when it was not made.
  List<String>? compositeFilters(String kind) =>
      switch (composites?['${kind}Filters']) {
        final List filters => filters.cast<String>(),
        _ => null,
      };
}

/// One master of a [DarkroomUniformDelivery].
extension type DarkroomDeliveredMaster(Map<dynamic, dynamic> json) {
  String get path => json['path'] as String;
  String get previewPath => json['previewPath'] as String;
  int get channels => json['channels'] as int;
}

/// What a render did with one step.
enum DarkroomStepOutcome {
  /// The operation ran and changed the image.
  applied,

  /// The step was toggled off, so the render skipped it by the operator's own
  /// instruction.
  disabled,

  /// The operation declined to run and said why. This is not a failure, and the
  /// reason is always shown.
  skipped,

  /// The render report carried no line for this step. Treating that as
  /// "applied" would claim an operation ran when nothing says it did.
  unreported;

  static DarkroomStepOutcome fromWire(String? wire) {
    switch (wire) {
      case 'applied':
        return DarkroomStepOutcome.applied;
      case 'disabled':
        return DarkroomStepOutcome.disabled;
      case 'skipped':
        return DarkroomStepOutcome.skipped;
      default:
        return DarkroomStepOutcome.unreported;
    }
  }
}

/// One line of a render report: what happened to the step at [index].
@immutable
class DarkroomStepReport {
  final int index;

  /// The operation the engine named for this line. The step card renders the
  /// recipe's own `(opId, opVersion)`; this is what the report attributed the
  /// outcome to, so a mismatch is visible rather than hidden.
  final String opId;

  final DarkroomStepOutcome outcome;

  /// The outcome word exactly as the report wrote it, or null when it wrote
  /// none.
  final String? outcomeWire;

  /// Why the operation declined, when it did. Null for every other outcome.
  final String? reason;

  /// What the operation measured while applying, verbatim from the report.
  /// An applied step is not always applied as written — crop publishes
  /// `clampedToImage` here when the recipe's rectangle did not fit the master
  /// it replayed over — and a card that ignores this wears plain "Applied"
  /// over an adjustment the engine stated.
  final Map<String, dynamic>? measured;

  /// The parameters that replay what this step measured, as a preview states
  /// them (`pinnedParams`), or null when it stated none.
  final Map<String, dynamic>? pinnedParams;

  const DarkroomStepReport({
    required this.index,
    required this.opId,
    required this.outcome,
    this.outcomeWire,
    required this.reason,
    this.measured,
    this.pinnedParams,
  });
}

/// What `validate` said about the step at [index].
@immutable
class DarkroomStepIssue {
  final int index;

  /// Whether this build registers the step's `(opId, opVersion)`.
  final bool registered;

  /// Whether the step's parameters passed the operation's own validation.
  final bool valid;

  /// The engine's message, in its own words. Null when the step is valid.
  final String? error;

  /// The newest version this build registers for the step's operation, when the
  /// step's own version is not registered.
  final int? latestVersion;

  const DarkroomStepIssue({
    required this.index,
    required this.registered,
    required this.valid,
    required this.error,
    required this.latestVersion,
  });

  bool get isClean => registered && valid;
}

/// The verdict of one `validate` call over a candidate step list.
@immutable
class DarkroomValidation {
  /// Whether the whole recipe validates — the ordering rules included.
  final bool ok;

  /// The engine's message for the recipe as a whole, null when [ok].
  final String? error;

  /// One entry per step, in order.
  final List<DarkroomStepIssue> steps;

  const DarkroomValidation({
    required this.ok,
    required this.error,
    required this.steps,
  });
}

/// What the engine did to turn a render into the RGBA the viewport paints.
///
/// The engine answers with an OBJECT, never a sentence: which transfer it
/// applied, which domain the render was in when it applied it, and — when the
/// transfer was the screen one — that transfer's own parameters. The three are
/// separate facts and none stands in for another: a screen transfer over
/// still-linear pixels is a display-only lift that no export carries, while
/// unit encoding of stretched pixels IS the recipe's own output.
@immutable
class DarkroomEncoding {
  /// The transfer the engine applied — `screen` for the display lift, `unit`
  /// for the render's own samples. Null when the reply named none.
  final String? applied;

  /// The domain the render was in — `linear` or `stretched`. Null when the
  /// reply named none.
  final String? sourceDomain;

  /// The screen transfer's own parameters, when the engine applied one and
  /// named them. Null otherwise.
  final Map<String, dynamic>? screenTransfer;

  const DarkroomEncoding({
    required this.applied,
    required this.sourceDomain,
    required this.screenTransfer,
  });

  /// The reply carried no encoding block, so nothing about the transfer is
  /// known. Rendered as the engine having named nothing rather than as any
  /// particular transfer.
  static const DarkroomEncoding unstated = DarkroomEncoding(
    applied: null,
    sourceDomain: null,
    screenTransfer: null,
  );

  /// The strip's sentence: what was applied, over what, and which half the
  /// engine left unstated when it left one unstated.
  String get sentence {
    final transfer = switch (applied) {
      'screen' => 'a screen transfer, applied for display only',
      'unit' => 'the rendered pixels as they are',
      null => null,
      final String named => 'a transfer the engine named "$named"',
    };
    final domain = switch (sourceDomain) {
      'linear' => 'still-linear pixels',
      'stretched' => 'stretched pixels',
      null => null,
      final String named => 'pixels the engine called "$named"',
    };
    if (transfer == null && domain == null) {
      return 'the engine did not name the display transfer it applied';
    }
    if (domain == null) {
      return '$transfer, over pixels whose domain the engine did not name';
    }
    if (transfer == null) {
      return 'over $domain, through a transfer the engine did not name';
    }
    return '$transfer, over $domain';
  }

  /// [sentence], so a caller that interpolates this value states the same fact
  /// the strip does rather than a Dart type name.
  @override
  String toString() => sentence;
}

/// Decode the operation catalogue from a `registry` reply.
///
/// Throws [DarkroomRecipeFormatException] when the reply names no operations:
/// an editor drawing controls without the ranges behind them would let the
/// operator write values the operation refuses.
DarkroomCatalog decodeDarkroomCatalog(Map<String, dynamic> reply) {
  final ops = reply['ops'];
  if (ops is! List) {
    throw const DarkroomRecipeFormatException(
      'Skotiq returned no list of processing steps, so no '
      'parameter ranges are known',
    );
  }
  final specs = <DarkroomOpSpec>[];
  for (final raw in ops) {
    if (raw is! Map<String, dynamic>) continue;
    final id = raw['id'];
    final version = darkroomInteger(raw['version']);
    if (id is! String || version == null) continue;
    final stageWire = raw['stage'];
    final summary = raw['summary'];
    final params = raw['params'];
    final threeChannels = raw['threeChannels'];
    specs.add(
      DarkroomOpSpec(
        id: id,
        version: version,
        stage: DarkroomOpStage.fromWire(stageWire is String ? stageWire : null),
        stageWire: stageWire is String ? stageWire : 'unstated',
        summary: summary is String ? summary : '',
        params: params is List ? _decodeParams(params) : const [],
        threeChannels: threeChannels is String ? threeChannels : null,
      ),
    );
  }
  if (specs.isEmpty) {
    throw const DarkroomRecipeFormatException(
      'Skotiq named no processing steps this build can render',
    );
  }
  return DarkroomCatalog(
    List.unmodifiable(specs),
    channelMixes: _decodeChannelMixes(reply['channelMixes']),
  );
}

List<DarkroomChannelMixPreset> _decodeChannelMixes(Object? raw) {
  if (raw is! List) return const [];
  final out = <DarkroomChannelMixPreset>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final palette = entry['palette'];
    final name = entry['name'];
    final mix = DarkroomChannelMix.fromJson(entry['mix']);
    if (palette is! String || mix == null) continue;
    out.add(
      DarkroomChannelMixPreset(
        palette: palette,
        name: name is String ? name : palette,
        mix: mix,
      ),
    );
  }
  return List.unmodifiable(out);
}

List<DarkroomParamSpec> _decodeParams(List<dynamic> raw) {
  final out = <DarkroomParamSpec>[];
  for (final entry in raw) {
    if (entry is! Map<String, dynamic>) continue;
    final name = entry['name'];
    if (name is! String) continue;
    final displayName = entry['displayName'];
    final kindWire = entry['kind'];
    final allowed = entry['allowed'];
    final allowedLabels = entry['allowedLabels'];
    final required = entry['required'];
    final independent = entry['independent'];
    final summary = entry['summary'];
    out.add(
      DarkroomParamSpec(
        name: name,
        // The wire key when the registry publishes no display name: a build
        // whose catalogue predates the field labels its controls with the key
        // it does have rather than with a name this file made up.
        displayName: displayName is String && displayName.trim().isNotEmpty
            ? displayName.trim()
            : name,
        kindWire: kindWire is String ? kindWire : 'unstated',
        kind: DarkroomParamKind.fromWire(kindWire is String ? kindWire : null),
        required: required is bool && required,
        min: darkroomNumber(entry['min']),
        max: darkroomNumber(entry['max']),
        length: darkroomInteger(entry['length']),
        allowed: allowed is List
            ? List.unmodifiable(allowed.whereType<String>())
            : const [],
        allowedLabels:
            allowed is List &&
                allowedLabels is List &&
                allowedLabels.length == allowed.length
            ? List.unmodifiable(allowedLabels.whereType<String>())
            : const [],
        defaultValue: entry['default'],
        // A parameter the registry does not describe as jointly constrained is
        // validated on its own; the flag is present on every row this build
        // publishes, and a missing flag is read as the stricter case so the
        // editor validates the pair rather than assuming it may not have to.
        independent: independent is bool && independent,
        summary: summary is String ? summary : '',
      ),
    );
  }
  return List.unmodifiable(out);
}

/// Decode the first-draft recipe out of a `registry` reply that carried a
/// `masterPath`.
///
/// Throws [DarkroomRecipeFormatException] when the reply carries no draft:
/// "draft for me" that silently produced an empty stack would look like an
/// operation that ran and decided on nothing.
List<DarkroomStep> decodeDarkroomDraft(Map<String, dynamic> reply) {
  final draft = DarkroomRegistryDraft.of(reply);
  if (draft == null) {
    throw const DarkroomRecipeFormatException(
      'Skotiq answered without a draft, so there are no '
      'measured parameters to build one from',
    );
  }
  if (draft.recipe == null) {
    throw const DarkroomRecipeFormatException(
      'the registry draft carries no recipe, so it names no operations',
    );
  }
  final steps = draft.steps;
  if (steps == null) {
    throw const DarkroomRecipeFormatException(
      'the registry draft recipe carries no step list',
    );
  }
  return decodeDarkroomStepList(steps);
}

/// The notes the registry recorded while composing a draft — the operations it
/// decided about and did not carry. Empty when the reply carried none.
List<RecipeDraftNote> decodeDarkroomDraftNotes(Map<String, dynamic> reply) =>
    List.unmodifiable(
      DarkroomRegistryDraft.of(
            reply,
          )?.notes(unstatedReason: 'Skotiq stated no reason') ??
          const <RecipeDraftNote>[],
    );

DarkroomValidation decodeDarkroomValidation(Map<String, dynamic> reply) {
  final ok = reply['ok'];
  final error = reply['error'];
  final steps = reply['steps'];
  final issues = <DarkroomStepIssue>[];
  if (steps is List) {
    for (final entry in steps) {
      if (entry is! Map<String, dynamic>) continue;
      final index = darkroomInteger(entry['index']);
      if (index == null) continue;
      final registered = entry['registered'];
      final valid = entry['valid'];
      final message = entry['error'];
      issues.add(
        DarkroomStepIssue(
          index: index,
          registered: registered is bool && registered,
          valid: valid is bool && valid,
          error: message is String ? message : null,
          latestVersion: darkroomInteger(entry['latestVersion']),
        ),
      );
    }
  }
  return DarkroomValidation(
    ok: ok is bool && ok,
    error: error is String && error.isNotEmpty ? error : null,
    steps: List.unmodifiable(issues),
  );
}

/// Decode the per-step outcomes out of a render report.
///
/// The report the preview carries nests the engine's own report under `report`;
/// a reply without it produces no entries, and the step cards then read
/// "not reported" rather than claiming every operation applied.
List<DarkroomStepReport> decodeDarkroomStepReports(
  Map<String, dynamic> report,
) => darkroomReportedSteps(report) ?? const [];

/// The per-step lines of a render report, or null when the reply carries no
/// step list at all.
List<DarkroomStepReport>? darkroomReportedSteps(Map<String, dynamic> report) {
  final inner = report['report'];
  if (inner is! Map<String, dynamic>) return null;
  final steps = inner['steps'];
  if (steps is! List) return null;
  final out = <DarkroomStepReport>[];
  for (final entry in steps) {
    if (entry is! Map<String, dynamic>) continue;
    final index = darkroomInteger(entry['index']);
    if (index == null) continue;
    final opId = entry['opId'];
    final outcome = entry['outcome'];
    final reason = entry['reason'];
    final measured = entry['measured'];
    final pinned = entry['pinnedParams'];
    out.add(
      DarkroomStepReport(
        index: index,
        opId: opId is String ? opId : 'unnamed operation',
        outcome: DarkroomStepOutcome.fromWire(
          outcome is String ? outcome : null,
        ),
        outcomeWire: outcome is String ? outcome : null,
        reason: reason is String && reason.isNotEmpty ? reason : null,
        measured: measured is Map<String, dynamic> ? measured : null,
        pinnedParams: pinned is Map<String, dynamic> ? pinned : null,
      ),
    );
  }
  return List.unmodifiable(out);
}

/// The line a render report carries for step [index], or null when it
/// carries none.
DarkroomStepReport? darkroomReportedStep(
  Map<String, dynamic> report,
  int index,
) {
  for (final step in darkroomReportedSteps(report) ?? const []) {
    if (step.index == index) return step;
  }
  return null;
}

/// Decode the `encoding` block of a render report.
///
/// The block is an object — `applied`, `sourceDomain`, and `screenTransfer`
/// when the engine lifted the picture for display. A reply that carries no
/// object leaves every field unstated, and the viewport then says the engine
/// named nothing rather than naming a transfer nothing reported.
DarkroomEncoding decodeDarkroomEncoding(Map<String, dynamic> report) {
  final encoding = report['encoding'];
  if (encoding is! Map<String, dynamic>) return DarkroomEncoding.unstated;
  final applied = encoding['applied'];
  final domain = encoding['sourceDomain'];
  final screen = encoding['screenTransfer'];
  return DarkroomEncoding(
    applied: applied is String && applied.isNotEmpty ? applied : null,
    sourceDomain: domain is String && domain.isNotEmpty ? domain : null,
    screenTransfer: screen is Map<String, dynamic> && screen.isNotEmpty
        ? Map<String, dynamic>.unmodifiable(screen)
        : null,
  );
}

/// The pyramid level a render answered at, or null when the reply did not name
/// one. A level nothing states is left unstated rather than assumed to be 0,
/// which would make the zoom readout claim master-resolution pixels.
int? decodeDarkroomLevel(Map<String, dynamic> report) {
  final level = report['level'];
  if (level is! Map<String, dynamic>) return null;
  return darkroomInteger(level['level']);
}

/// Rendered pixels per master pixel for a render, or null when the reply did
/// not state the level's scale.
double? decodeDarkroomScaleFromMaster(Map<String, dynamic> report) {
  final level = report['level'];
  if (level is! Map<String, dynamic>) return null;
  final scale = darkroomNumber(level['scaleFromMaster']);
  if (scale == null || scale <= 0) return null;
  return scale;
}
