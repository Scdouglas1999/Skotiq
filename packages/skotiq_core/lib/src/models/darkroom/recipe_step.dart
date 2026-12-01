/// One step of a Darkroom recipe, and the stored step list it is read from.
///
/// The step format is the recipe engine's (`imaging/src/recipe/model.rs`,
/// `RecipeStep`); `recipes.steps_json` and the `.skrecipe` sidecars store it,
/// so the keys and their order stay exactly as the engine writes them.
library;

import 'dart:convert';

import 'package:meta/meta.dart';

import 'recipe_sidecar.dart';

/// The ids of the operations the engine registers
/// (`imaging/src/recipe/registry.rs` `builtin_ops`). Held to
/// `test_fixtures/darkroom_ops/catalog.json` by `recipe_step_test.dart`.
abstract final class DarkroomOpIds {
  static const String backgroundExtract = 'background_extract';
  static const String stretch = 'stretch';
  static const String crop = 'crop';
  static const String colorCalibrate = 'color_calibrate';
  static const String denoise = 'denoise';
  static const String starReduce = 'star_reduce';
  static const String saturation = 'saturation';
  static const String curves = 'curves';
  static const String channelCombine = 'channel_combine';
  static const String scnr = 'scnr';
  static const String chromaDenoise = 'chroma_denoise';

  static const List<String> all = [
    backgroundExtract,
    stretch,
    crop,
    colorCalibrate,
    denoise,
    starReduce,
    saturation,
    curves,
    channelCombine,
    scnr,
    chromaDenoise,
  ];
}

/// The version of every operation this build writes steps for. A step keeps
/// the version it was written with; this is only what a new step is given.
const int kDarkroomOpVersion = 1;

/// One operation invocation in a recipe.
///
/// The field names are the recipe engine's own wire keys (`opId`, `opVersion`,
/// `params`, `enabled`); the engine decodes with `deny_unknown_fields`, so a key
/// this class invents would be refused rather than ignored, which is why
/// [identity] is never written by [toJson].
@immutable
class DarkroomStep {
  /// Registry id of the operation (`background_extract`, `stretch`, ...).
  final String opId;

  /// Registry version. A recipe keeps rendering with the version it was written
  /// with, so the editor never rewrites this on its own.
  final int opVersion;

  /// The operation's parameters. A key that is absent means the operation reads
  /// its own documented default, which is why the editor writes a key only when
  /// the operator moves that control.
  final Map<String, dynamic> params;

  /// `false` renders as if the step were absent while the step and its
  /// parameters survive: the non-destructive disable.
  final bool enabled;

  /// This step's identity for the lifetime of an editor session.
  ///
  /// Every edit rebuilds the step as a new immutable value, so neither the
  /// object nor the position identifies it. The step card's widget key and the
  /// per-step verdicts and render outcomes join on this token, so a report is
  /// never read onto a step the engine never had.
  ///
  /// Fresh for a step decoded from the row or built by a draft; carried
  /// unchanged through [copyWith] and [withParam].
  final Object identity;

  DarkroomStep({
    required this.opId,
    required this.opVersion,
    required this.params,
    required this.enabled,
    Object? identity,
  }) : identity = identity ?? Object();

  /// Decode one entry of a stored step array.
  ///
  /// Throws [DarkroomRecipeFormatException] when a required key is missing or
  /// carries the wrong type: a step with no `opId` names no operation, and
  /// substituting one would render a recipe the operator never wrote.
  ///
  /// [index] is the entry's 0-based position in the array; every sentence
  /// counts it from 1, the way the engine's own refusals, the step cards and
  /// the export file names do.
  factory DarkroomStep.fromJson(Object? raw, {required int index}) {
    final ordinal = index + 1;
    if (raw is! Map<String, dynamic>) {
      throw DarkroomRecipeFormatException(
        'step $ordinal is ${darkroomJsonKind(raw)}, and every step is a JSON '
        'object',
      );
    }
    final opId = raw['opId'];
    if (opId is! String || opId.isEmpty) {
      throw DarkroomRecipeFormatException(
        'step $ordinal names no operation (its "opId" is ${raw['opId']})',
      );
    }
    final version = raw['opVersion'];
    if (version is! int) {
      throw DarkroomRecipeFormatException(
        'step $ordinal ($opId) carries no integer "opVersion", so no '
        'registered operation version can be matched to it',
      );
    }
    // The engine's schema requires `enabled`, so its absence is a format fault
    // rather than an implied "on".
    final enabled = raw['enabled'];
    if (enabled is! bool) {
      throw DarkroomRecipeFormatException(
        'step $ordinal ($opId) carries no boolean "enabled", so whether it '
        'renders is unstated',
      );
    }
    // The engine's serde default for `params` is the empty object.
    final params = raw['params'];
    return DarkroomStep(
      opId: opId,
      opVersion: version,
      params: params is Map<String, dynamic>
          ? Map<String, dynamic>.from(params)
          : const <String, dynamic>{},
      enabled: enabled,
    );
  }

  /// The wire form the recipe engine decodes.
  Map<String, dynamic> toJson() => {
    'opId': opId,
    'opVersion': opVersion,
    'params': params,
    'enabled': enabled,
  };

  DarkroomStep copyWith({Map<String, dynamic>? params, bool? enabled}) {
    return DarkroomStep(
      opId: opId,
      opVersion: opVersion,
      params: params ?? this.params,
      enabled: enabled ?? this.enabled,
      identity: identity,
    );
  }

  /// The same step with [name] set to [value], or removed when [value] is null.
  ///
  /// Removing restores the operation's own documented default rather than
  /// freezing today's value into the recipe.
  DarkroomStep withParam(String name, Object? value) {
    final next = Map<String, dynamic>.from(params);
    if (value == null) {
      next.remove(name);
    } else {
      next[name] = value;
    }
    return copyWith(params: next);
  }

  @override
  String toString() => 'DarkroomStep($opId@$opVersion, enabled=$enabled)';
}

/// Decode a stored `recipes.steps_json` payload.
///
/// Throws [DarkroomRecipeFormatException] when the payload is not a step array
/// or a step is malformed.
List<DarkroomStep> decodeDarkroomSteps(String stepsJson) {
  final Object? decoded;
  try {
    decoded = jsonDecode(stepsJson);
  } on FormatException catch (error) {
    throw DarkroomRecipeFormatException(
      'the stored step list is not JSON: ${error.message}',
    );
  }
  if (decoded is! List) {
    throw DarkroomRecipeFormatException(
      'the stored step list is ${darkroomJsonKind(decoded)}, and a recipe '
      'stores a JSON array of steps',
    );
  }
  return decodeDarkroomStepList(decoded);
}

/// Decode an already-parsed step array (a draft's, a sidecar's).
///
/// Throws [DarkroomRecipeFormatException] when a step is malformed.
List<DarkroomStep> decodeDarkroomStepList(List<Object?> steps) => [
  for (var i = 0; i < steps.length; i++)
    DarkroomStep.fromJson(steps[i], index: i),
];

/// How many entries a stored `steps_json` array holds, or null when it is not
/// a JSON array. The entries themselves are not checked.
int? darkroomStepCount(String stepsJson) {
  final Object? decoded;
  try {
    decoded = jsonDecode(stepsJson);
  } on FormatException {
    return null;
  }
  return decoded is List ? decoded.length : null;
}

/// Whether a stored step list opens with a channel combination, which makes
/// its recipe a color composite of several masters. An unreadable list is not
/// a composite.
bool isCompositeStepsJson(String stepsJson) {
  try {
    final steps = jsonDecode(stepsJson);
    return steps is List &&
        steps.isNotEmpty &&
        steps.first is Map &&
        (steps.first as Map)['opId'] == DarkroomOpIds.channelCombine;
  } on FormatException {
    return false;
  }
}
