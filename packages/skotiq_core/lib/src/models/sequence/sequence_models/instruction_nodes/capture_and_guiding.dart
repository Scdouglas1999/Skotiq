// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

class SlewNode extends SequenceNode {
  final bool useTargetCoords;
  final double? customRa;
  final double? customDec;

  SlewNode({
    super.id,
    super.name = 'Slew to Target',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.useTargetCoords = true,
    this.customRa,
    this.customDec,
  });

  @override
  NodeKind<SlewNode> get kind => NodeKinds.slew;

  @override
  SlewNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    bool? useTargetCoords,
    double? customRa,
    double? customDec,
  }) {
    return SlewNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      useTargetCoords: useTargetCoords ?? this.useTargetCoords,
      customRa: customRa ?? this.customRa,
      customDec: customDec ?? this.customDec,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    useTargetCoords,
    customRa,
    customDec,
  ];
}

/// Center target (plate solve + sync + slew). How close counts as centered
/// is the operator's Settings > Plate solving > Centering tolerance, one
/// setting for every centering.
class CenterNode extends SequenceNode {
  final int maxAttempts;
  final bool useTargetCoords;
  final double? customRa;
  final double? customDec;

  /// Exposure duration for plate solve captures (seconds)
  final double exposureDuration;

  /// Filter to use for plate solve captures (null = current filter)
  final String? filter;

  CenterNode({
    super.id,
    super.name = 'Center Target',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.maxAttempts = 5,
    this.useTargetCoords = true,
    this.customRa,
    this.customDec,
    this.exposureDuration = 5.0,
    this.filter,
  });

  @override
  NodeKind<CenterNode> get kind => NodeKinds.center;

  @override
  CenterNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? maxAttempts,
    bool? useTargetCoords,
    double? customRa,
    double? customDec,
    double? exposureDuration,
    String? filter,
    bool clearFilter = false,
  }) {
    return CenterNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      maxAttempts: maxAttempts ?? this.maxAttempts,
      useTargetCoords: useTargetCoords ?? this.useTargetCoords,
      customRa: customRa ?? this.customRa,
      customDec: customDec ?? this.customDec,
      exposureDuration: exposureDuration ?? this.exposureDuration,
      filter: clearFilter ? null : (filter ?? this.filter),
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    maxAttempts,
    useTargetCoords,
    customRa,
    customDec,
    exposureDuration,
    filter,
  ];
}

/// Sky-brightness adaptive exposure config carried on
/// an [ExposureNode] (or as a global default in app settings). Mirrors
/// the Rust `AdaptiveExposureConfig`. Plain immutable value class with
/// hand-rolled equality so we stay consistent with the rest of the
/// sequence-models package (no freezed annotations here).
@Freezed(fromJson: true, toJson: true)
abstract class AdaptiveExposureConfig with _$AdaptiveExposureConfig {
  const AdaptiveExposureConfig._();

  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory AdaptiveExposureConfig({
    /// Target SNR (informational; the current adapter scales by sky-
    /// background flux ratio rather than aiming at a numeric target).
    @Default(30.0) double targetSnr,

    /// Sky brightness in mag/arcsec² that the node's configured nominal
    /// exposure is calibrated for.
    @Default(21.5) double referenceSkyBrightnessMag,

    /// Global minimum exposure clamp (seconds).
    @Default(5.0) double minExposureSecs,

    /// Global maximum exposure clamp (seconds).
    @Default(600.0) double maxExposureSecs,

    /// Per-filter enable map. Filter name -> bool. Empty => apply globally.
    @Default(<String, bool>{}) Map<String, bool> perFilterEnabled,

    /// Per-filter minimum exposure overrides (seconds).
    @Default(<String, double>{}) Map<String, double> perFilterMinSecs,

    /// Per-filter maximum exposure overrides (seconds).
    @Default(<String, double>{}) Map<String, double> perFilterMaxSecs,

    /// Global enable toggle. When false the whole config is a no-op
    /// regardless of per-filter map content.
    @Default(true) bool enabled,
  }) = _AdaptiveExposureConfig;

  factory AdaptiveExposureConfig.fromJson(Map<String, dynamic> json) =>
      _$AdaptiveExposureConfigFromJson(json);

  /// Whether the adapter wants to act on the given filter. Mirrors the
  /// Rust `is_enabled_for_filter`.
  bool isEnabledForFilter(String? filter) {
    if (!enabled) return false;
    if (filter == null) return true;
    final per = perFilterEnabled[filter];
    if (per != null) return per;
    return perFilterEnabled.isEmpty;
  }

  /// Resolve the per-filter min clamp (per-filter wins over global).
  double minForFilter(String? filter) {
    if (filter != null) {
      final per = perFilterMinSecs[filter];
      if (per != null) return per;
    }
    return minExposureSecs;
  }

  /// Resolve the per-filter max clamp (per-filter wins over global).
  double maxForFilter(String? filter) {
    if (filter != null) {
      final per = perFilterMaxSecs[filter];
      if (per != null) return per;
    }
    return maxExposureSecs;
  }
}

class ExposureNode extends SequenceNode {
  final double durationSecs;
  final int count;
  final FrameType frameType;
  final String? filter;

  /// Filter position (0-based index). When set, used instead of filter name for reliability.
  final int? filterIndex;
  final int? gain;
  final int? offset;

  /// The camera read mode this step's frames are taken in, by the name the
  /// camera lists. Null takes the equipment profile's default.
  final String? readoutMode;
  final BinningMode binning;
  final int? ditherEvery;
  final List<Map<String, dynamic>> triggers;

  /// Per-node sky-brightness adaptive exposure config.
  /// `null` means "use the global default from app settings"; an
  /// explicit value overrides the global default for this node.
  final AdaptiveExposureConfig? adaptiveExposure;

  ExposureNode({
    super.id,
    super.name = 'Take Exposures',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.durationSecs = 60.0,
    this.count = 10,
    this.frameType = FrameType.light,
    this.filter,
    this.filterIndex,
    this.gain,
    this.offset,
    this.readoutMode,
    this.binning = BinningMode.one,
    this.ditherEvery = 3,
    this.triggers = const [],
    this.adaptiveExposure,
  });

  double get totalDurationSecs => durationSecs * count;

  @override
  NodeKind<ExposureNode> get kind => NodeKinds.exposure;

  @override
  ExposureNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? durationSecs,
    int? count,
    FrameType? frameType,
    String? filter,
    int? filterIndex,
    // Passing `filter`/`filterIndex` installs those values; omitting them keeps
    // the current ones. To CLEAR the filter (switch back to unfiltered/'(None)'),
    // pass `clearFilter: true` — it wins over `filter`/`filterIndex` and nulls
    // BOTH, so the editor's "(None)" selection is a single `copyWith` call.
    bool clearFilter = false,
    int? gain,
    int? offset,
    // `clearReadoutMode: true` goes back to the profile's default.
    String? readoutMode,
    bool clearReadoutMode = false,
    BinningMode? binning,
    int? ditherEvery,
    List<Map<String, dynamic>>? triggers,
    // Plain `?? this.X` semantics: passing `adaptiveExposure: someConfig`
    // installs an explicit per-node override; omitting it keeps the
    // current value. To CLEAR the override (reset to "use global default"),
    // pass `clearAdaptiveExposure: true` — this wins over `adaptiveExposure`
    // and nulls the field, so the editor's "use global default" reset is a
    // single `copyWith` call rather than a hand-rebuilt node.
    AdaptiveExposureConfig? adaptiveExposure,
    bool clearAdaptiveExposure = false,
  }) {
    return ExposureNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      durationSecs: durationSecs ?? this.durationSecs,
      count: count ?? this.count,
      frameType: frameType ?? this.frameType,
      filter: clearFilter ? null : (filter ?? this.filter),
      filterIndex: clearFilter ? null : (filterIndex ?? this.filterIndex),
      gain: gain ?? this.gain,
      offset: offset ?? this.offset,
      readoutMode: clearReadoutMode ? null : (readoutMode ?? this.readoutMode),
      binning: binning ?? this.binning,
      ditherEvery: ditherEvery ?? this.ditherEvery,
      triggers: triggers ?? this.triggers,
      adaptiveExposure: clearAdaptiveExposure
          ? null
          : (adaptiveExposure ?? this.adaptiveExposure),
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    durationSecs,
    count,
    frameType,
    filter,
    filterIndex,
    gain,
    offset,
    readoutMode,
    binning,
    ditherEvery,
    triggers,
    adaptiveExposure,
  ];
}

/// Autofocus instruction
///
/// When [useSettingsDefaults] is true, the node's own values are ignored at
/// execution time and the persisted AppSettings AF parameters are used instead.
/// This lets users configure AF in one place and have all sequencer AF nodes
/// follow those settings automatically.
class AutofocusNode extends SequenceNode {
  final AutofocusMethod method;
  final int stepSize;
  final int stepsOut;
  final int exposuresPerPoint;
  final double exposureDuration;

  /// When true, ignore node-level values and use AppSettings defaults at runtime.
  final bool useSettingsDefaults;

  /// Maximum time in seconds the autofocus run is allowed to take before it
  /// is aborted and treated as a failure. Default 600s (10 minutes).
  final double maxDurationSecs;

  AutofocusNode({
    super.id,
    super.name = 'Autofocus',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.method = AutofocusMethod.vCurve,
    this.stepSize = 100,
    this.stepsOut = 7,
    this.exposuresPerPoint = 1,
    this.exposureDuration = 3.0,
    this.useSettingsDefaults = true,
    this.maxDurationSecs = 600.0,
  });

  @override
  NodeKind<AutofocusNode> get kind => NodeKinds.autofocus;

  @override
  AutofocusNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    AutofocusMethod? method,
    int? stepSize,
    int? stepsOut,
    int? exposuresPerPoint,
    double? exposureDuration,
    bool? useSettingsDefaults,
    double? maxDurationSecs,
  }) {
    return AutofocusNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      method: method ?? this.method,
      stepSize: stepSize ?? this.stepSize,
      stepsOut: stepsOut ?? this.stepsOut,
      exposuresPerPoint: exposuresPerPoint ?? this.exposuresPerPoint,
      exposureDuration: exposureDuration ?? this.exposureDuration,
      useSettingsDefaults: useSettingsDefaults ?? this.useSettingsDefaults,
      maxDurationSecs: maxDurationSecs ?? this.maxDurationSecs,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    method,
    stepSize,
    stepsOut,
    exposuresPerPoint,
    exposureDuration,
    useSettingsDefaults,
    maxDurationSecs,
  ];
}

/// Dither instruction
/// Mirror of Rust `DitherPattern`
/// (sequencer/src/node/instructions/dither/wire.rs). `random` produces classic
/// uncorrelated offsets each call; `grid` cycles through an NxN grid of
/// positions, which yields more uniform sky coverage.
enum DitherPattern { random, grid }

class DitherNode extends SequenceNode {
  final double pixels;
  final double settleTime;
  final double settlePixels;

  /// Maximum time to wait for settling after dither (seconds)
  final double settleTimeout;

  /// If true, only dither in RA (useful for dec backlash-prone setups)
  final bool raOnly;

  /// Dither pattern selection. [DitherPattern.random] is classic; [DitherPattern.grid]
  /// walks a [gridSize] x [gridSize] grid for systematic coverage.
  final DitherPattern pattern;

  /// Grid side length (N for NxN) used when [pattern] is [DitherPattern.grid].
  /// Ignored for [DitherPattern.random]. Must be >= 2.
  final int gridSize;

  DitherNode({
    super.id,
    super.name = 'Dither',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.pixels = 5.0,
    this.settleTime = 30.0,
    this.settlePixels = 1.5,
    this.settleTimeout = 120.0,
    this.raOnly = false,
    this.pattern = DitherPattern.random,
    this.gridSize = 3,
  });

  @override
  NodeKind<DitherNode> get kind => NodeKinds.dither;

  @override
  DitherNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? pixels,
    double? settleTime,
    double? settlePixels,
    double? settleTimeout,
    bool? raOnly,
    DitherPattern? pattern,
    int? gridSize,
  }) {
    return DitherNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      pixels: pixels ?? this.pixels,
      settleTime: settleTime ?? this.settleTime,
      settlePixels: settlePixels ?? this.settlePixels,
      settleTimeout: settleTimeout ?? this.settleTimeout,
      raOnly: raOnly ?? this.raOnly,
      pattern: pattern ?? this.pattern,
      gridSize: gridSize ?? this.gridSize,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    pixels,
    settleTime,
    settlePixels,
    settleTimeout,
    raOnly,
    pattern,
    gridSize,
  ];
}

/// Start guiding instruction - connects to PHD2 and starts guiding
class StartGuidingNode extends SequenceNode {
  final double settlePixels;
  final double settleTime;
  final double settleTimeout;
  final bool autoSelectStar;

  StartGuidingNode({
    super.id,
    super.name = 'Start Guiding',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.settlePixels = 1.5,
    this.settleTime = 10.0,
    this.settleTimeout = 60.0,
    this.autoSelectStar = true,
  });

  @override
  NodeKind<StartGuidingNode> get kind => NodeKinds.startGuiding;

  @override
  StartGuidingNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? settlePixels,
    double? settleTime,
    double? settleTimeout,
    bool? autoSelectStar,
  }) {
    return StartGuidingNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      settlePixels: settlePixels ?? this.settlePixels,
      settleTime: settleTime ?? this.settleTime,
      settleTimeout: settleTimeout ?? this.settleTimeout,
      autoSelectStar: autoSelectStar ?? this.autoSelectStar,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    settlePixels,
    settleTime,
    settleTimeout,
    autoSelectStar,
  ];
}

/// Stop guiding instruction - stops PHD2 guiding
class StopGuidingNode extends SequenceNode {
  StopGuidingNode({
    super.id,
    super.name = 'Stop Guiding',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
  });

  @override
  NodeKind<StopGuidingNode> get kind => NodeKinds.stopGuiding;

  @override
  StopGuidingNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
  }) {
    return StopGuidingNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
    );
  }
}

final _slewUseTarget = NodeField<SlewNode, bool>(
  'useTargetCoords',
  (n) => n.useTargetCoords,
  FieldCodec.flag,
);

final _slewRa = NodeField<SlewNode, double?>(
  'customRa',
  (n) => n.customRa,
  FieldCodec.optionalReal,
);

final _slewDec = NodeField<SlewNode, double?>(
  'customDec',
  (n) => n.customDec,
  FieldCodec.optionalReal,
);

final _slewKind = NodeKind<SlewNode>(
  wireName: 'SlewToTarget',
  legacyNames: const ['slew'],
  icon: 'compass',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.mount},
  stage: NodeStage.aim,
  activity: NodeActivity.slew,
  create: SlewNode.new,
  fields: [_slewUseTarget, _slewRa, _slewDec],
  build: (v) => SlewNode(
    useTargetCoords: v(_slewUseTarget),
    customRa: v(_slewRa),
    customDec: v(_slewDec),
  ),
  describe: (n) => n.useTargetCoords
      ? 'Slew (target coords)'
      : 'Slew (RA ${n.customRa}, Dec ${n.customDec})',
  diff: [
    NodeDiffLine.of(_slewUseTarget, 'Uses target coords'),
    NodeDiffLine.of(_slewRa, 'Custom RA', _orNone),
    NodeDiffLine.of(_slewDec, 'Custom Dec', _orNone),
  ],
);

final _centerUseTarget = NodeField<CenterNode, bool>(
  'useTargetCoords',
  (n) => n.useTargetCoords,
  FieldCodec.flag,
);

final _centerRa = NodeField<CenterNode, double?>(
  'customRa',
  (n) => n.customRa,
  FieldCodec.optionalReal,
);

final _centerDec = NodeField<CenterNode, double?>(
  'customDec',
  (n) => n.customDec,
  FieldCodec.optionalReal,
);

final _centerAttempts = NodeField<CenterNode, int>(
  'maxAttempts',
  (n) => n.maxAttempts,
  FieldCodec.integer,
);

final _centerExposure = NodeField<CenterNode, double>(
  'exposureDuration',
  (n) => n.exposureDuration,
  FieldCodec.real,
);

final _centerFilter = NodeField<CenterNode, String?>(
  'filter',
  (n) => n.filter,
  FieldCodec.optionalText,
);

final _centerKind = NodeKind<CenterNode>(
  wireName: 'CenterTarget',
  legacyNames: const ['center'],
  icon: 'crosshair',
  category: NodeCategory.instruction,
  timed: true,
  filters: (node) => [node.filter],
  renameFilter: (node, rename) =>
      node.filter == null ? node : node.copyWith(filter: rename(node.filter!)),
  requiredDevices: const {DeviceType.mount, DeviceType.camera},
  stage: NodeStage.aim,
  activity: NodeActivity.center,
  create: CenterNode.new,
  fields: [
    _centerUseTarget,
    _centerRa,
    _centerDec,
    _centerAttempts,
    _centerExposure,
    _centerFilter,
  ],
  build: (v) => CenterNode(
    useTargetCoords: v(_centerUseTarget),
    customRa: v(_centerRa),
    customDec: v(_centerDec),
    maxAttempts: v(_centerAttempts),
    exposureDuration: v(_centerExposure),
    filter: v(_centerFilter),
  ),
  describe: (n) => 'Center (${n.maxAttempts} attempts)',
  diff: [NodeDiffLine.of(_centerAttempts, 'Max attempts')],
);

/// The recovery action token: the database spells `continueExecution` as
/// `continue`, and an unreadable database token has always meant "continue"
/// (see [RecoveryNode]'s `absentIn`).
bool _namesFilter(String? filter) => filter != null && filter.trim().isNotEmpty;

final _exposureDuration = NodeField<ExposureNode, double>(
  'durationSecs',
  (n) => n.durationSecs,
  FieldCodec.real,
);

final _exposureCount = NodeField<ExposureNode, int>(
  'count',
  (n) => n.count,
  FieldCodec.integer,
);

final _exposureFrameType = NodeField<ExposureNode, FrameType>(
  'frameType',
  (n) => n.frameType,
  FieldCodec.named(FrameType.values),
);

final _exposureFilter = NodeField<ExposureNode, String?>(
  'filter',
  (n) => n.filter,
  FieldCodec.optionalText,
);

final _exposureFilterIndex = NodeField<ExposureNode, int?>(
  'filterIndex',
  (n) => n.filterIndex,
  FieldCodec.optionalInteger,
);

final _exposureGain = NodeField<ExposureNode, int?>(
  'gain',
  (n) => n.gain,
  FieldCodec.optionalInteger,
);

final _exposureOffset = NodeField<ExposureNode, int?>(
  'offset',
  (n) => n.offset,
  FieldCodec.optionalInteger,
);

final _exposureReadoutMode = NodeField<ExposureNode, String?>(
  'readoutMode',
  (n) => n.readoutMode,
  FieldCodec.optionalText,
);

final _exposureBinning = NodeField<ExposureNode, BinningMode>(
  'binning',
  (n) => n.binning,
  FieldCodec.named(BinningMode.values),
);

final _exposureDitherEvery = NodeField<ExposureNode, int?>(
  'ditherEvery',
  (n) => n.ditherEvery,
  FieldCodec.optionalInteger,
);

final _exposureTriggers = NodeField<ExposureNode, List<Map<String, dynamic>>>(
  'triggers',
  (n) => n.triggers,
  FieldCodec.objects,
);

final _exposureAdaptive = NodeField<ExposureNode, AdaptiveExposureConfig?>(
  'adaptiveExposure',
  (n) => n.adaptiveExposure,
  FieldCodec.json((c) => c!.toJson(), AdaptiveExposureConfig.fromJson),
  alternateKeys: const ['adaptive_exposure'],
);

final _exposureKind = NodeKind<ExposureNode>(
  wireName: 'TakeExposure',
  legacyNames: const ['exposure'],
  icon: 'camera',
  category: NodeCategory.instruction,
  timed: true,
  filters: (node) => [node.filter],
  renameFilter: (node, rename) {
    final filter = node.filter;
    if (filter == null || rename(filter) == filter) return node;
    return node.copyWith(clearFilter: true).copyWith(filter: rename(filter));
  },
  requiredDevices: const {DeviceType.camera},
  devicesBySettings: (node) => {
    if (node.filterIndex != null || _namesFilter(node.filter))
      DeviceType.filterWheel,
  },
  stage: NodeStage.capture,
  activity: NodeActivity.capture,
  create: ExposureNode.new,
  fields: [
    _exposureDuration,
    _exposureCount,
    _exposureFrameType,
    _exposureFilter,
    _exposureFilterIndex,
    _exposureGain,
    _exposureOffset,
    _exposureReadoutMode,
    _exposureBinning,
    _exposureDitherEvery,
    _exposureTriggers,
    _exposureAdaptive,
  ],
  build: (v) => ExposureNode(
    durationSecs: v(_exposureDuration),
    count: v(_exposureCount),
    frameType: v(_exposureFrameType),
    filter: v(_exposureFilter),
    filterIndex: v(_exposureFilterIndex),
    gain: v(_exposureGain),
    offset: v(_exposureOffset),
    readoutMode: v(_exposureReadoutMode),
    binning: v(_exposureBinning),
    ditherEvery: v(_exposureDitherEvery),
    triggers: v(_exposureTriggers),
    adaptiveExposure: v(_exposureAdaptive),
  ),
  describe: (n) {
    final filter = (n.filter == null || n.filter!.isEmpty)
        ? 'Unfiltered'
        : n.filter!;
    return 'Exposure ${QuantityFormat.exposure(n.durationSecs, space: false)} '
        'x${n.count} ($filter)';
  },
  diff: [
    NodeDiffLine.of(_exposureDuration, 'Exposure duration', _storedSeconds),
    NodeDiffLine.of(_exposureCount, 'Frame count'),
    NodeDiffLine.of(_exposureFrameType, 'Frame type', (v) => v.name),
    NodeDiffLine.of(_exposureFilter, 'Filter', _orNone),
    NodeDiffLine.of(
      _exposureFilterIndex,
      'Filter index',
      (v) => v?.toString() ?? '(auto)',
    ),
    NodeDiffLine.of(_exposureGain, exposureGainDiffLabel, _orDefault),
    NodeDiffLine.of(_exposureOffset, 'Offset', _orDefault),
    NodeDiffLine.of(
      _exposureReadoutMode,
      'Read mode',
      (v) => v ?? '(profile default)',
    ),
    NodeDiffLine.of(_exposureBinning, 'Binning', (v) => v.name),
    NodeDiffLine.of(
      _exposureDitherEvery,
      'Dither every',
      (v) => v?.toString() ?? '(off)',
    ),
    NodeDiffLine.summary('Triggers', (n) => '${n.triggers.length}'),
  ],
  captures: (n) => [
    (filter: n.filter, count: n.count, exposureSecs: n.durationSecs),
  ],
);

final FieldCodec<AutofocusMethod> _autofocusMethodCodec = FieldCodec.custom(
  encode: (method, store) => method.name,
  decode: (raw, store) => autofocusMethodFromWire(raw),
);

final _focusMethod = NodeField<AutofocusNode, AutofocusMethod>(
  'method',
  (n) => n.method,
  _autofocusMethodCodec,
);

final _focusStepSize = NodeField<AutofocusNode, int>(
  'stepSize',
  (n) => n.stepSize,
  FieldCodec.integer,
);

final _focusStepsOut = NodeField<AutofocusNode, int>(
  'stepsOut',
  (n) => n.stepsOut,
  FieldCodec.integer,
);

final _focusPerPoint = NodeField<AutofocusNode, int>(
  'exposuresPerPoint',
  (n) => n.exposuresPerPoint,
  FieldCodec.integer,
);

final _focusExposure = NodeField<AutofocusNode, double>(
  'exposureDuration',
  (n) => n.exposureDuration,
  FieldCodec.real,
);

final _focusUseSettings = NodeField<AutofocusNode, bool>(
  'useSettingsDefaults',
  (n) => n.useSettingsDefaults,
  FieldCodec.flag,
);

final _focusMaxSecs = NodeField<AutofocusNode, double>(
  'maxDurationSecs',
  (n) => n.maxDurationSecs,
  FieldCodec.real,
);

final _autofocusKind = NodeKind<AutofocusNode>(
  wireName: 'Autofocus',
  legacyNames: const ['autofocus'],
  icon: 'focus',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.camera, DeviceType.focuser},
  stage: NodeStage.prepare,
  activity: NodeActivity.focus,
  create: AutofocusNode.new,
  fields: [
    _focusMethod,
    _focusStepSize,
    _focusStepsOut,
    _focusPerPoint,
    _focusExposure,
    _focusUseSettings,
    _focusMaxSecs,
  ],
  build: (v) => AutofocusNode(
    method: v(_focusMethod),
    stepSize: v(_focusStepSize),
    stepsOut: v(_focusStepsOut),
    exposuresPerPoint: v(_focusPerPoint),
    exposureDuration: v(_focusExposure),
    useSettingsDefaults: v(_focusUseSettings),
    maxDurationSecs: v(_focusMaxSecs),
  ),
  describe: (n) => 'Autofocus (${n.method.name})',
  diff: [
    NodeDiffLine.of(_focusMethod, 'Method', (v) => v.name),
    NodeDiffLine.of(_focusStepSize, 'Step size'),
    NodeDiffLine.of(_focusExposure, 'Exposure', _storedSeconds),
  ],
);

final _ditherPixels = NodeField<DitherNode, double>(
  'pixels',
  (n) => n.pixels,
  FieldCodec.real,
);

final _ditherSettlePixels = NodeField<DitherNode, double>(
  'settlePixels',
  (n) => n.settlePixels,
  FieldCodec.real,
);

final _ditherSettleTime = NodeField<DitherNode, double>(
  'settleTime',
  (n) => n.settleTime,
  FieldCodec.real,
);

final _ditherSettleTimeout = NodeField<DitherNode, double>(
  'settleTimeout',
  (n) => n.settleTimeout,
  FieldCodec.real,
);

final _ditherRaOnly = NodeField<DitherNode, bool>(
  'raOnly',
  (n) => n.raOnly,
  FieldCodec.flag,
);

final _ditherPattern = NodeField<DitherNode, DitherPattern>(
  'pattern',
  (n) => n.pattern,
  FieldCodec.named(DitherPattern.values),
);

final _ditherGridSize = NodeField<DitherNode, int>(
  'gridSize',
  (n) => n.gridSize,
  FieldCodec.integer,
);

final _ditherKind = NodeKind<DitherNode>(
  wireName: 'Dither',
  legacyNames: const ['dither'],
  icon: 'shuffle',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.guider},
  activity: NodeActivity.guide,
  create: DitherNode.new,
  fields: [
    _ditherPixels,
    _ditherSettlePixels,
    _ditherSettleTime,
    _ditherSettleTimeout,
    _ditherRaOnly,
    _ditherPattern,
    _ditherGridSize,
  ],
  build: (v) => DitherNode(
    pixels: v(_ditherPixels),
    settlePixels: v(_ditherSettlePixels),
    settleTime: v(_ditherSettleTime),
    settleTimeout: v(_ditherSettleTimeout),
    raOnly: v(_ditherRaOnly),
    pattern: v(_ditherPattern),
    gridSize: v(_ditherGridSize),
  ),
  describe: (n) => 'Dither ${n.pixels.toStringAsFixed(1)}px',
  diff: [
    NodeDiffLine.of(_ditherPixels, 'Pixels'),
    NodeDiffLine.of(_ditherSettlePixels, 'Settle pixels'),
    NodeDiffLine.of(_ditherRaOnly, 'RA only'),
    NodeDiffLine.of(_ditherPattern, 'Pattern', (v) => v.name),
    NodeDiffLine.of(_ditherGridSize, 'Grid size', (v) => '${v}x$v'),
  ],
);

final _guideSettlePixels = NodeField<StartGuidingNode, double>(
  'settlePixels',
  (n) => n.settlePixels,
  FieldCodec.real,
);

final _guideSettleTime = NodeField<StartGuidingNode, double>(
  'settleTime',
  (n) => n.settleTime,
  FieldCodec.real,
);

final _guideSettleTimeout = NodeField<StartGuidingNode, double>(
  'settleTimeout',
  (n) => n.settleTimeout,
  FieldCodec.real,
);

final _guideAutoSelect = NodeField<StartGuidingNode, bool>(
  'autoSelectStar',
  (n) => n.autoSelectStar,
  FieldCodec.flag,
);

final _startGuidingKind = NodeKind<StartGuidingNode>(
  wireName: 'StartGuiding',
  legacyNames: const ['startGuiding'],
  icon: 'crosshair',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.guider},
  stage: NodeStage.prepare,
  activity: NodeActivity.guide,
  create: StartGuidingNode.new,
  fields: [
    _guideSettlePixels,
    _guideSettleTime,
    _guideSettleTimeout,
    _guideAutoSelect,
  ],
  build: (v) => StartGuidingNode(
    settlePixels: v(_guideSettlePixels),
    settleTime: v(_guideSettleTime),
    settleTimeout: v(_guideSettleTimeout),
    autoSelectStar: v(_guideAutoSelect),
  ),
  describe: (n) => 'Start guiding',
  diff: [
    NodeDiffLine.of(_guideSettlePixels, 'Settle pixels'),
    NodeDiffLine.of(_guideSettleTime, 'Settle time', _storedSeconds),
    NodeDiffLine.of(_guideAutoSelect, 'Auto select star'),
  ],
);

final _stopGuidingKind = NodeKind<StopGuidingNode>(
  wireName: 'StopGuiding',
  legacyNames: const ['stopGuiding'],
  icon: 'x-circle',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.guider},
  activity: NodeActivity.guide,
  create: StopGuidingNode.new,
  fields: const [],
  build: (v) => StopGuidingNode(),
  describe: (n) => 'Stop guiding',
);
