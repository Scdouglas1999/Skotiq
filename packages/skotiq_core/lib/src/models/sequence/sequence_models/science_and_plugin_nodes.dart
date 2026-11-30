// ignore_for_file: invalid_annotation_target

part of '../sequence_models.dart';

/// Per-frame photometric quality gates. Mirrors the Rust
/// `PhotometryQualityGates` struct one-to-one. Frames failing any gate
/// are routed to the Image Grading reject folder and their
/// `photometry_measurements` row is marked outlier.
@Freezed(fromJson: true, toJson: true)
abstract class PhotometryQualityGates with _$PhotometryQualityGates {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory PhotometryQualityGates({
    /// Minimum target SNR. AAVSO research-grade default is 50.
    @Default(50.0) double minSnr,

    /// Maximum acceptable FWHM in arcseconds. Default 5".
    @Default(5.0) double maxFwhmArcsec,

    /// When true, frames where any reference star failed to extract are
    /// rejected.
    @Default(true) bool requireAllRefsVisible,

    /// Maximum airmass. AAVSO Bright Star Monitor cut-off ≈ 2.5.
    @Default(2.5) double maxAirmass,
  }) = _PhotometryQualityGates;

  factory PhotometryQualityGates.fromJson(Map<String, dynamic> json) =>
      _$PhotometryQualityGatesFromJson(json);
}

/// The photometric filter names a photometry step accepts. The sequencer's
/// `PHOTOMETRIC_FILTER_BANDS` is the same list, held together by
/// `test_fixtures/wire_words/photometric_bands.json`.
const Set<String> kPhotometricFilterBands = {
  'V',
  'B',
  'R',
  'I',
  'U',
  'g',
  'r',
  'i',
  'z',
  "g'",
  "r'",
  "i'",
  "z'",
  'Clear',
  'CV',
  'CR',
  'CB',
};

bool isPhotometricFilterBand(String name) =>
    kPhotometricFilterBands.contains(name.trim());

/// Cadence-enforced photometric capture node. Mirrors the Rust
/// `NodeType::SciencePhotometry(SciencePhotometryConfig)` variant.
///
/// The node delegates per-frame capture to the standard
/// `TakeExposure` pipeline and layers in per-frame photometric
/// reduction (instrumental + differential magnitude) + cadence
/// tracking. Frames failing the configured quality gates are routed
/// to the Image Grading reject path.
class SciencePhotometryNode extends SequenceNode {
  /// Target object identifier (catalogue ID, e.g. "V0376 Per").
  final String targetDesignation;

  /// Catalogue IDs of reference stars used for differential photometry.
  /// Empty when [applyDifferential] is false.
  final List<String> referenceStars;

  /// Maximum inter-frame start-to-start gap (seconds) before a
  /// cadence-broken warning is emitted. 0.0 disables the check.
  /// Default 2.0s.
  final double maxCadenceGapSecs;

  /// Photometric filter (one of [kPhotometricFilterBands]).
  final String filter;

  /// Per-frame exposure duration in seconds.
  final double exposureSecs;

  /// Number of frames to capture in the burst.
  final int count;

  /// When true, the runtime extracts the target's instrumental
  /// magnitude from each captured frame in real time and writes a row
  /// to `photometry_measurements`.
  final bool reduceLive;

  /// When true (and [reduceLive] is true), additionally computes the
  /// differential magnitude against [referenceStars].
  final bool applyDifferential;

  final PhotometryQualityGates quality;

  final int? gain;

  final int? offset;

  final BinningMode binning;

  SciencePhotometryNode({
    super.id,
    super.name = 'Science Photometry',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.targetDesignation = '',
    this.referenceStars = const [],
    this.maxCadenceGapSecs = 2.0,
    this.filter = 'Clear',
    this.exposureSecs = 60.0,
    this.count = 60,
    this.reduceLive = true,
    this.applyDifferential = true,
    this.quality = const PhotometryQualityGates(),
    this.gain,
    this.offset,
    this.binning = BinningMode.one,
  });

  bool get isPhotometricFilter => isPhotometricFilterBand(filter);

  /// True when the configured cadence is structurally invalid. The
  /// runtime computes the start-to-start gap and compares it against
  /// `exposure_secs + max_cadence_gap_secs`, so the only nonsense
  /// values are negative or NaN. We treat `< 0` as impossible.
  bool get hasImpossibleCadence => maxCadenceGapSecs < 0.0;

  @override
  NodeKind<SciencePhotometryNode> get kind => NodeKinds.sciencePhotometry;

  @override
  SciencePhotometryNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? targetDesignation,
    List<String>? referenceStars,
    double? maxCadenceGapSecs,
    String? filter,
    double? exposureSecs,
    int? count,
    bool? reduceLive,
    bool? applyDifferential,
    PhotometryQualityGates? quality,
    // Plain `?? this.X` for gain and offset. To clear back to null
    // (i.e. "no per-node override; use the device default"), pass
    // `clearGain: true` / `clearOffset: true`, which win over the
    // corresponding value arg and null the field.
    int? gain,
    int? offset,
    bool clearGain = false,
    bool clearOffset = false,
    BinningMode? binning,
  }) {
    return SciencePhotometryNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      targetDesignation: targetDesignation ?? this.targetDesignation,
      referenceStars: referenceStars ?? this.referenceStars,
      maxCadenceGapSecs: maxCadenceGapSecs ?? this.maxCadenceGapSecs,
      filter: filter ?? this.filter,
      exposureSecs: exposureSecs ?? this.exposureSecs,
      count: count ?? this.count,
      reduceLive: reduceLive ?? this.reduceLive,
      applyDifferential: applyDifferential ?? this.applyDifferential,
      quality: quality ?? this.quality,
      gain: clearGain ? null : (gain ?? this.gain),
      offset: clearOffset ? null : (offset ?? this.offset),
      binning: binning ?? this.binning,
    );
  }

  /// Serialise to the JSON shape expected by the Rust
  /// `SciencePhotometryConfig` (snake_case keys, externally tagged).
  Map<String, dynamic> toRustConfigJson() => {
    'target_designation': targetDesignation,
    'reference_stars': referenceStars,
    'max_cadence_gap_secs': maxCadenceGapSecs,
    'filter': filter,
    'exposure_secs': exposureSecs,
    'count': count,
    'reduce_live': reduceLive,
    'apply_differential': applyDifferential,
    'quality': quality.toJson(),
    'gain': gain,
    'offset': offset,
    'binning': _binningModeToRustString(binning),
  };

  factory SciencePhotometryNode.fromRustConfigJson(
    Map<String, dynamic> json, {
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
  }) {
    final refs =
        (json['reference_stars'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList(growable: false) ??
        const <String>[];
    final qualityJson = json['quality'];
    final quality = qualityJson is Map<String, dynamic>
        ? PhotometryQualityGates.fromJson(qualityJson)
        : const PhotometryQualityGates();
    return SciencePhotometryNode(
      id: id,
      name: name ?? 'Science Photometry',
      isEnabled: isEnabled ?? true,
      childIds: childIds ?? const [],
      parentId: parentId,
      orderIndex: orderIndex ?? 0,
      comment: comment,
      targetDesignation: (json['target_designation'] as String?) ?? '',
      referenceStars: refs,
      maxCadenceGapSecs:
          (json['max_cadence_gap_secs'] as num?)?.toDouble() ?? 2.0,
      filter: (json['filter'] as String?) ?? 'Clear',
      exposureSecs: (json['exposure_secs'] as num?)?.toDouble() ?? 60.0,
      count: (json['count'] as num?)?.toInt() ?? 60,
      reduceLive: json['reduce_live'] as bool? ?? true,
      applyDifferential: json['apply_differential'] as bool? ?? true,
      quality: quality,
      gain: (json['gain'] as num?)?.toInt(),
      offset: (json['offset'] as num?)?.toInt(),
      binning: _rustStringToBinningMode(json['binning'] as String?),
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    targetDesignation,
    referenceStars,
    maxCadenceGapSecs,
    filter,
    exposureSecs,
    count,
    reduceLive,
    applyDifferential,
    quality,
    gain,
    offset,
    binning,
  ];
}

/// Operator-configured backup plan consulted by
/// `RecoveryActionType.switchTargetOrFilter`. Mirrors the Rust
/// `TransparencyBackupPlan` struct.
///
/// Either [backupFilter] or [backupTargetId] may be set independently
/// (or both). When both are null the recovery action falls back to
/// `PauseAndWaitForClear` rather than silently no-oping.
@Freezed(fromJson: true, toJson: true)
abstract class TransparencyBackupPlan with _$TransparencyBackupPlan {
  const TransparencyBackupPlan._();

  @JsonSerializable(fieldRename: FieldRename.snake, includeIfNull: true)
  const factory TransparencyBackupPlan({
    /// Filter to switch to when transparency drops (e.g. `"Lum"`).
    String? backupFilter,

    /// Sequence node id to skip to when transparency drops.
    String? backupTargetId,

    /// Optional human-readable description surfaced in the UI / logs.
    String? description,
  }) = _TransparencyBackupPlan;

  factory TransparencyBackupPlan.fromJson(Map<String, dynamic> json) =>
      _$TransparencyBackupPlanFromJson(json);

  bool get isEmpty => backupFilter == null && backupTargetId == null;
}

/// Plugin-contributed sequence instruction.
///
/// Holds the metadata required to identify a plugin-authored node in the
/// sequence tree (`pluginId`, `nodeTypeId`) and the opaque plugin-authored
/// JSON config that the Dart-side `PluginNodeExecutor` will pass to
/// `PluginSequenceNode.execute` at runtime. The Rust executor only forwards
/// these fields verbatim — every interpretation of `configJson` happens on
/// the Dart side.
///
/// The node is a *leaf*: container behaviour is owned by the plugin itself
/// (which can fan out internally via the plugin event bus / nested executor
/// hooks), so the editor refuses child drops.
///
/// Serialisation contract (Rust `NodeType::PluginNode`):
///
/// ```json
/// {
///   "type": "PluginNode",
///   "plugin_id": "<pluginId>",
///   "node_type_id": "<nodeTypeId>",
///   "config_json": "<configJson>",
///   "display_name": "<name>",
///   "timeout_secs": <timeoutSecs?>
/// }
/// ```
class PluginInstructionNode extends SequenceNode {
  /// The [pluginId] of a step the native sequencer runs that the app has no
  /// node for (a plan loaded over the API with a Flat Wizard step, say). Its
  /// [nodeTypeId] is the native type and its [configJson] the native step,
  /// which the executor serializer sends back unchanged.
  static const String nativeStepPluginId = 'skotiq.native';

  /// Whether this is a native step shown as a plugin node; see
  /// [nativeStepPluginId].
  bool get isNativeStep => pluginId == nativeStepPluginId;

  /// Stable plugin identifier the host registered the owning plugin under
  /// (e.g. `com.example.pushover`).
  final String pluginId;

  /// Stable per-plugin node-type id (e.g. `pushover.notify`). Combined with
  /// [pluginId] this is the composite registry key the Dart-side executor
  /// uses to look up the plugin's `SequenceNodeDefinition`.
  final String nodeTypeId;

  /// Opaque JSON blob the plugin author owns. The dispatcher passes this
  /// through `jsonDecode` and hands the resulting map to
  /// `PluginSequenceNode.execute(params)`. Defaults to `'{}'` so a
  /// freshly-dropped palette node round-trips through `jsonDecode` cleanly.
  final String configJson;

  /// Optional per-node timeout override (seconds); see [effectiveTimeoutSecs].
  final int? timeoutSecs;

  /// Human-readable plugin name surfaced in logs / properties panel. Mirrors
  /// the [pluginId] registration; pinned to the node so importing a
  /// sequence whose owning plugin is currently unavailable still shows a
  /// sensible label.
  final String pluginName;

  /// Icon hint forwarded from the plugin's `SequenceNodeDefinition`. The
  /// palette widget falls back to the generic puzzle-piece icon when the
  /// hint is unknown.
  final String iconHint;

  PluginInstructionNode({
    super.id,
    super.name = 'Plugin Node',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    required this.pluginId,
    required this.nodeTypeId,
    this.configJson = '{}',
    this.timeoutSecs,
    this.pluginName = '',
    this.iconHint = 'puzzle',
  });

  /// How long the run waits for the plugin: the step's own timeout, or the
  /// native default when it sets none (0 counts as none).
  int get effectiveTimeoutSecs => switch (timeoutSecs) {
    final int secs when secs > 0 => secs,
    _ => nativePluginTimeoutSecs,
  };

  @override
  NodeKind<PluginInstructionNode> get kind => NodeKinds.plugin;

  @override
  String get iconName => iconHint;

  /// Composite registry key, mirroring `PluginNodeRegistration.composeKey`.
  /// Lives here so the executor can build the lookup key without depending
  /// on the plugins package.
  String get registrationKey => '$pluginId::$nodeTypeId';

  @override
  PluginInstructionNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? pluginId,
    String? nodeTypeId,
    String? configJson,
    int? timeoutSecs,
    String? pluginName,
    String? iconHint,
  }) {
    return PluginInstructionNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      pluginId: pluginId ?? this.pluginId,
      nodeTypeId: nodeTypeId ?? this.nodeTypeId,
      configJson: configJson ?? this.configJson,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
      pluginName: pluginName ?? this.pluginName,
      iconHint: iconHint ?? this.iconHint,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    pluginId,
    nodeTypeId,
    configJson,
    timeoutSecs,
    pluginName,
    iconHint,
  ];
}

final _scienceTarget = NodeField<SciencePhotometryNode, String>(
  'targetDesignation',
  (n) => n.targetDesignation,
  FieldCodec.text,
);

final _scienceRefs = NodeField<SciencePhotometryNode, List<String>>(
  'referenceStars',
  (n) => n.referenceStars,
  FieldCodec.texts,
);

final _scienceCadence = NodeField<SciencePhotometryNode, double>(
  'maxCadenceGapSecs',
  (n) => n.maxCadenceGapSecs,
  FieldCodec.real,
);

final _scienceFilter = NodeField<SciencePhotometryNode, String>(
  'filter',
  (n) => n.filter,
  FieldCodec.text,
);

final _scienceExposure = NodeField<SciencePhotometryNode, double>(
  'exposureSecs',
  (n) => n.exposureSecs,
  FieldCodec.real,
);

final _scienceCount = NodeField<SciencePhotometryNode, int>(
  'count',
  (n) => n.count,
  FieldCodec.integer,
);

final _scienceReduceLive = NodeField<SciencePhotometryNode, bool>(
  'reduceLive',
  (n) => n.reduceLive,
  FieldCodec.flag,
);

final _scienceDifferential = NodeField<SciencePhotometryNode, bool>(
  'applyDifferential',
  (n) => n.applyDifferential,
  FieldCodec.flag,
);

final _scienceQuality =
    NodeField<SciencePhotometryNode, PhotometryQualityGates>(
      'quality',
      (n) => n.quality,
      FieldCodec.json((q) => q.toJson(), PhotometryQualityGates.fromJson),
    );

final _scienceGain = NodeField<SciencePhotometryNode, int?>(
  'gain',
  (n) => n.gain,
  FieldCodec.optionalInteger,
);

final _scienceOffset = NodeField<SciencePhotometryNode, int?>(
  'offset',
  (n) => n.offset,
  FieldCodec.optionalInteger,
);

final _scienceBinning = NodeField<SciencePhotometryNode, BinningMode>(
  'binning',
  (n) => n.binning,
  FieldCodec.named(BinningMode.values),
);

final _sciencePhotometryKind = NodeKind<SciencePhotometryNode>(
  wireName: 'SciencePhotometry',
  legacyNames: const ['sciencePhotometry', 'science_photometry'],
  icon: 'analytics',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.camera, DeviceType.filterWheel},
  create: SciencePhotometryNode.new,
  fields: [
    _scienceTarget,
    _scienceRefs,
    _scienceCadence,
    _scienceFilter,
    _scienceExposure,
    _scienceCount,
    _scienceReduceLive,
    _scienceDifferential,
    _scienceQuality,
    _scienceGain,
    _scienceOffset,
    _scienceBinning,
  ],
  build: (v) => SciencePhotometryNode(
    targetDesignation: v(_scienceTarget),
    referenceStars: v(_scienceRefs),
    maxCadenceGapSecs: v(_scienceCadence),
    filter: v(_scienceFilter),
    exposureSecs: v(_scienceExposure),
    count: v(_scienceCount),
    reduceLive: v(_scienceReduceLive),
    applyDifferential: v(_scienceDifferential),
    quality: v(_scienceQuality),
    gain: v(_scienceGain),
    offset: v(_scienceOffset),
    binning: v(_scienceBinning),
  ),
  describe: (n) =>
      'Photometry (${n.targetDesignation}, ${n.filter}, '
      '${n.count}x${QuantityFormat.exposure(n.exposureSecs, space: false)})',
  diff: [
    NodeDiffLine.of(_scienceTarget, 'Target designation'),
    NodeDiffLine.of(_scienceFilter, 'Filter'),
    NodeDiffLine.of(_scienceExposure, 'Exposure (s)'),
    NodeDiffLine.of(_scienceCount, 'Count'),
    NodeDiffLine.of(_scienceCadence, 'Cadence gap (s)'),
    NodeDiffLine.summary('Reference stars', (n) => n.referenceStars.join(',')),
  ],
  captures: (n) => [
    (filter: n.filter, count: n.count, exposureSecs: n.exposureSecs),
  ],
);

final _pluginId = NodeField<PluginInstructionNode, String>(
  'pluginId',
  (n) => n.pluginId,
  FieldCodec.text,
);

final _pluginNodeTypeId = NodeField<PluginInstructionNode, String>(
  'nodeTypeId',
  (n) => n.nodeTypeId,
  FieldCodec.text,
);

final _pluginConfig = NodeField<PluginInstructionNode, String>(
  'configJson',
  (n) => n.configJson,
  FieldCodec.text,
);

final _pluginTimeout = NodeField<PluginInstructionNode, int?>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.optionalInteger,
);

final _pluginName = NodeField<PluginInstructionNode, String>(
  'pluginName',
  (n) => n.pluginName,
  FieldCodec.text,
);

final _pluginIcon = NodeField<PluginInstructionNode, String>(
  'iconHint',
  (n) => n.iconHint,
  FieldCodec.text,
);

final _pluginKind = NodeKind<PluginInstructionNode>(
  wireName: 'PluginNode',
  legacyNames: const ['pluginNode', 'plugin_node'],
  icon: 'puzzle',
  category: NodeCategory.instruction,
  timed: true,
  create: () => PluginInstructionNode(pluginId: '', nodeTypeId: ''),
  fields: [
    _pluginId,
    _pluginNodeTypeId,
    _pluginConfig,
    _pluginTimeout,
    _pluginName,
    _pluginIcon,
  ],
  build: (v) => PluginInstructionNode(
    pluginId: v(_pluginId),
    nodeTypeId: v(_pluginNodeTypeId),
    configJson: v(_pluginConfig),
    timeoutSecs: v(_pluginTimeout),
    pluginName: v(_pluginName),
    iconHint: v(_pluginIcon),
  ),
  describe: (n) {
    final source = n.pluginName.isEmpty ? n.pluginId : n.pluginName;
    return 'Plugin: ${n.name} ($source)';
  },
  diff: [
    NodeDiffLine.of(_pluginId, 'Plugin id'),
    NodeDiffLine.of(_pluginNodeTypeId, 'Node type id'),
    NodeDiffLine.of(_pluginConfig, 'Config'),
    NodeDiffLine.of(_pluginTimeout, 'Timeout (s)', _orDefault),
  ],
);
