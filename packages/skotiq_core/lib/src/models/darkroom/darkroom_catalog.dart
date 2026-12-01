/// The Darkroom operation catalog as the engine's `registry` reply publishes
/// it (`processing/src/darkroom/schema.rs` `ops_json`): every registered
/// operation version with its stage and parameter table, and the narrowband
/// channel mixes. Decoded by `decodeDarkroomCatalog` in `darkroom_replies.dart`.
library;

import 'package:meta/meta.dart';

import 'recipe_step.dart';

/// The domain an operation emits: the rule that orders the stack.
enum DarkroomOpStage {
  /// Emits linear pixels. A linear operation cannot run after a stretched one.
  linear,

  /// Emits stretched (display-domain) pixels.
  stretched,

  /// The registry named a stage this build does not model. The editor states
  /// the token rather than guessing which side of the stretch it belongs on.
  unmodelled;

  /// The wire token, or [DarkroomOpStage.unmodelled] when it is not one this
  /// build knows.
  static DarkroomOpStage fromWire(String? wire) {
    switch (wire) {
      case 'linear':
        return DarkroomOpStage.linear;
      case 'stretched':
        return DarkroomOpStage.stretched;
      default:
        return DarkroomOpStage.unmodelled;
    }
  }
}

/// The JSON type of one operation parameter, as the registry publishes it.
enum DarkroomParamKind {
  /// A finite float.
  number,

  /// A non-negative integer.
  integer,

  /// One of the spec's `allowed` tokens.
  enumerated,

  /// A fixed-length array of finite floats.
  numberArray,

  /// A variable-length array of finite floats.
  numberList,

  /// `true` or `false`.
  boolean,

  /// A structured value the draft measured, such as a color composite's
  /// registration. Shown as a summary and left alone.
  object,

  /// The weight of each narrowband master in red, green and blue.
  channelMix,

  /// The registry named a type this build's editor draws no control for. The
  /// value is shown as its JSON text and left alone, which is the only honest
  /// rendering: inventing a control for an unknown type would write values the
  /// operation may refuse.
  unrepresented;

  static DarkroomParamKind fromWire(String? wire) {
    switch (wire) {
      case 'number':
        return DarkroomParamKind.number;
      case 'integer':
        return DarkroomParamKind.integer;
      case 'enum':
        return DarkroomParamKind.enumerated;
      case 'numberArray':
        return DarkroomParamKind.numberArray;
      case 'numberList':
        return DarkroomParamKind.numberList;
      case 'boolean':
        return DarkroomParamKind.boolean;
      case 'object':
        return DarkroomParamKind.object;
      case 'channelMix':
        return DarkroomParamKind.channelMix;
      default:
        return DarkroomParamKind.unrepresented;
    }
  }
}

/// One parameter of one operation version, as the registry documents it.
@immutable
class DarkroomParamSpec {
  /// Wire key.
  final String name;

  /// What the control's label reads, with the unit the registry states.
  ///
  /// The wire key is the recipe engine's own vocabulary — `d`, `b`,
  /// `blackPoint` — and a control labelled with it asks the operator to know
  /// the engine's field names. The registry publishes a display name beside
  /// every key; when it publishes none this falls back to [name], because the
  /// wire key is then the only name that exists and inventing a prettier one
  /// would label the control with something no schema states.
  final String displayName;

  /// The type token exactly as the registry wrote it, so an unmodelled kind can
  /// be named in the message that explains why it has no control.
  final String kindWire;

  final DarkroomParamKind kind;

  final bool required;

  /// Lowest accepted value, or null when the registry states no floor.
  final double? min;

  /// Highest accepted value, or null when the registry states no ceiling.
  final double? max;

  /// Exact element count for a `numberArray`.
  final int? length;

  /// Accepted tokens for an `enum`; empty for every other kind.
  final List<String> allowed;

  /// What the editor calls each of [allowed], in the same order; empty when
  /// the registry names none.
  final List<String> allowedLabels;

  /// The value the operation reads when the key is absent, or null when the
  /// parameter is required (or when its absence means something other than a
  /// value).
  final Object? defaultValue;

  /// Whether the parameter is validated on its own. `false` means it is
  /// constrained jointly with another one, so a control that changed it alone
  /// could be refused for a reason its own range does not show.
  final bool independent;

  /// What the parameter does, in the registry's words.
  final String summary;

  const DarkroomParamSpec({
    required this.name,
    required this.displayName,
    required this.kindWire,
    required this.kind,
    required this.required,
    required this.min,
    required this.max,
    required this.length,
    required this.allowed,
    this.allowedLabels = const [],
    required this.defaultValue,
    required this.independent,
    required this.summary,
  });
}

/// One registered operation version, as the registry documents it.
@immutable
class DarkroomOpSpec {
  final String id;
  final int version;
  final DarkroomOpStage stage;

  /// The stage token exactly as the registry wrote it.
  final String stageWire;

  final String summary;
  final List<DarkroomParamSpec> params;

  /// For an operation the engine runs on three-channel images only, what it
  /// requires in the words of its own refusal; null when any channel count
  /// is accepted.
  final String? threeChannels;

  const DarkroomOpSpec({
    required this.id,
    required this.version,
    required this.stage,
    required this.stageWire,
    required this.summary,
    required this.params,
    this.threeChannels,
  });

  DarkroomParamSpec? param(String name) {
    for (final spec in params) {
      if (spec.name == name) return spec;
    }
    return null;
  }
}

/// The operation catalogue this build renders.
@immutable
class DarkroomCatalog {
  /// Every registered `(id, version)` with its stage and parameter table.
  final List<DarkroomOpSpec> ops;

  /// The narrowband palettes as the weights each one is.
  final List<DarkroomChannelMixPreset> channelMixes;

  const DarkroomCatalog(this.ops, {this.channelMixes = const []});

  /// The documentation for one step's operation, or null when this build
  /// registers no such version — which is exactly what `validate` reports as an
  /// unregistered step.
  DarkroomOpSpec? specFor(DarkroomStep step) => spec(step.opId, step.opVersion);

  /// The documentation for operation [id] at [version], or null when this
  /// build registers no such version.
  DarkroomOpSpec? spec(String id, int version) {
    for (final op in ops) {
      if (op.id == id && op.version == version) return op;
    }
    return null;
  }

  /// The stage the step's operation emits, or null when this build registers
  /// no such version.
  DarkroomOpStage? stageOf(DarkroomStep step) => specFor(step)?.stage;

  /// Where [steps] breaks the engine's stage rule (`recipe/render.rs`
  /// `validate`): a linear-stage operation after a stretched one. Null when it
  /// does not.
  ///
  /// The steps are walked in order, as the engine walks them: the first
  /// stretched-stage step is remembered and the first linear-stage step after
  /// it is the break. A switched-off step still carries its stage into the
  /// rule. A step whose operation this build does not register, or whose stage
  /// it does not model, carries none.
  DarkroomStageBreak? stageOrderBreak(List<DarkroomStep> steps) {
    int? stretchedAt;
    for (var i = 0; i < steps.length; i++) {
      final stage = stageOf(steps[i]);
      if (stage == DarkroomOpStage.stretched) {
        stretchedAt ??= i;
      } else if (stage == DarkroomOpStage.linear && stretchedAt != null) {
        return (linear: i, stretched: stretchedAt);
      }
    }
    return null;
  }

  /// Where a new step for [op] goes in [steps] so the stack keeps the stage
  /// order, or null when its stage is one this build does not model.
  ///
  /// A stretched operation goes on the end. A linear one goes in front of the
  /// first stretched step, the last position the rule leaves for it, which
  /// keeps every step already in the stack where it is. Stages are read as
  /// [stageOrderBreak] reads them.
  int? insertIndexFor(List<DarkroomStep> steps, DarkroomOpSpec op) {
    switch (op.stage) {
      case DarkroomOpStage.stretched:
        return steps.length;
      case DarkroomOpStage.unmodelled:
        return null;
      case DarkroomOpStage.linear:
        for (var i = 0; i < steps.length; i++) {
          if (stageOf(steps[i]) == DarkroomOpStage.stretched) return i;
        }
        return steps.length;
    }
  }
}

/// A broken stage order: the linear-stage step at [linear] runs after the
/// stretched-stage step at [stretched]. Both index the steps that were checked,
/// from 0.
typedef DarkroomStageBreak = ({int linear, int stretched});

/// The output channels of a channel mix, in row order.
const List<String> kDarkroomMixChannels = ['red', 'green', 'blue'];

/// The narrowband masters a channel mix reads, in column order.
const List<String> kDarkroomMixRoles = ['hAlpha', 'oiii', 'sii'];

/// How much of each narrowband master goes into red, green and blue.
@immutable
class DarkroomChannelMix {
  final Map<String, Map<String, double>> _weights;

  const DarkroomChannelMix._(this._weights);

  /// Read a stored `mix`, or null when [raw] is not one.
  static DarkroomChannelMix? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final weights = <String, Map<String, double>>{};
    for (final channel in kDarkroomMixChannels) {
      final row = raw[channel];
      if (row is! Map) continue;
      weights[channel] = {
        for (final entry in row.entries)
          if (entry.value is num)
            '${entry.key}': (entry.value as num).toDouble(),
      };
    }
    return DarkroomChannelMix._(weights);
  }

  /// The weight of [role] in [channel]. A master a row does not name has no
  /// share of that channel, which is how the engine reads it too.
  double weight(String channel, String role) => _weights[channel]?[role] ?? 0;

  double total(String channel, List<String> roles) =>
      roles.fold(0, (sum, role) => sum + weight(channel, role));

  DarkroomChannelMix withWeight(String channel, String role, double value) {
    return DarkroomChannelMix._({
      ..._weights,
      channel: {...?_weights[channel], role: value},
    });
  }

  /// The masters this mix gives any share to.
  Set<String> get roles => {
    for (final row in _weights.values)
      for (final entry in row.entries)
        if (entry.value != 0) entry.key,
  };

  /// Whether this and [other] weigh [roles] the same in every channel.
  bool matches(DarkroomChannelMix other, List<String> roles) {
    for (final channel in kDarkroomMixChannels) {
      for (final role in roles) {
        if (weight(channel, role) != other.weight(channel, role)) return false;
      }
    }
    return true;
  }

  /// The stored form, with every one of [roles] written in every row so the
  /// recipe states each weight rather than implying the zeros.
  Map<String, dynamic> toJson(List<String> roles) => {
    for (final channel in kDarkroomMixChannels)
      channel: {for (final role in roles) role: weight(channel, role)},
  };
}

/// A narrowband palette and the weights it is.
@immutable
class DarkroomChannelMixPreset {
  /// The palette's wire token (`sho`, `hoo`).
  final String palette;

  /// Its name in words (`SHO (Hubble palette)`).
  final String name;

  final DarkroomChannelMix mix;

  const DarkroomChannelMixPreset({
    required this.palette,
    required this.name,
    required this.mix,
  });

  /// The name without its gloss: `SHO`.
  String get shortName => name.split(' (').first;
}

/// The palette of a hand-set channel mix, as the native composite names it;
/// a combine step's params carry it under `palette`.
const String kDarkroomCustomPaletteId = 'custom';

/// The narrowband masters a `channel_combine` step lists, in the column order
/// a channel mix shows them.
List<String> darkroomMixRolesOf(DarkroomStep step) {
  final inputs = step.params['inputs'];
  if (inputs is! List) return const [];
  final listed = {
    for (final input in inputs)
      if (input is Map) input['role'],
  };
  return [
    for (final role in kDarkroomMixRoles)
      if (listed.contains(role)) role,
  ];
}
