part of '../darkroom_controller.dart';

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

  /// The words the step card prints.
  String get label {
    switch (this) {
      case DarkroomOpStage.linear:
        return 'Linear';
      case DarkroomOpStage.stretched:
        return 'Stretched';
      case DarkroomOpStage.unmodelled:
        return 'Stage unstated';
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

  /// True when a continuous control can span this parameter's range.
  ///
  /// A slider over `blackPoint`'s documented ±1e12 range moves by 4×10⁹ per
  /// pixel of travel, so wide-ranged parameters take a typed field instead. The
  /// threshold is a span a slider can resolve to roughly one part in a thousand
  /// across a panel a few hundred pixels wide.
  bool get isSliderRanged {
    final lo = min;
    final hi = max;
    if (lo == null || hi == null) return false;
    if (!lo.isFinite || !hi.isFinite) return false;
    final span = hi - lo;
    return span > 0 && span <= kDarkroomSliderMaxSpan;
  }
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
  DarkroomOpSpec? specFor(DarkroomStep step) {
    for (final op in ops) {
      if (op.id == step.opId && op.version == step.opVersion) return op;
    }
    return null;
  }
}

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

  /// Why the operation declined, when it did. Null for every other outcome.
  final String? reason;

  /// What the operation measured while applying, verbatim from the report.
  /// An applied step is not always applied as written — crop publishes
  /// `clampedToImage` here when the recipe's rectangle did not fit the master
  /// it replayed over — and a card that ignores this wears plain "Applied"
  /// over an adjustment the engine stated.
  final Map<String, dynamic>? measured;

  const DarkroomStepReport({
    required this.index,
    required this.opId,
    required this.outcome,
    required this.reason,
    this.measured,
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

/// The pixels of one render, in the shape [AstroImageViewer] decodes.
@immutable
class DarkroomPreviewImage {
  final int width;
  final int height;
  final bool isColor;

  /// Row-major RGBA8 samples, four bytes per pixel.
  final Uint8List rgba;

  /// The display transfer the engine applied — a still-linear stage is shown
  /// through a screen transfer, and saying so is what keeps the picture from
  /// being read as the recipe's own output.
  final DarkroomEncoding encoding;

  /// The pyramid level rendered (level 0 is the master's own pixels), or null
  /// when the reply named none.
  final int? level;

  /// Rendered pixels per master pixel at [level] — `1.0` at level 0, `0.5` one
  /// level down, and so on. The zoom readout multiplies by it so the percentage
  /// on screen is relative to the MASTER, not to whichever level happened to be
  /// cheap enough to render. Null when the reply stated no scale, and the
  /// readout then says so rather than claiming master-resolution pixels.
  final double? scaleFromMaster;

  const DarkroomPreviewImage({
    required this.width,
    required this.height,
    required this.isColor,
    required this.rgba,
    required this.encoding,
    required this.level,
    required this.scaleFromMaster,
  });
}

/// A master that has no recipe yet, and the two ways to give it one.
@immutable
class DarkroomStartOffer {
  final int masterId;

  /// The target the master was integrated for, carried onto the new recipe so
  /// the row keeps the same identity the master has.
  final int? targetId;

  final String masterName;
  final String masterFitsPath;
  final int channels;
  final int width;
  final int height;

  const DarkroomStartOffer({
    required this.masterId,
    required this.targetId,
    required this.masterName,
    required this.masterFitsPath,
    required this.channels,
    required this.width,
    required this.height,
  });

  /// True when the master has the three channels the color calibration fits.
  bool get isColor => channels == 3;
}
