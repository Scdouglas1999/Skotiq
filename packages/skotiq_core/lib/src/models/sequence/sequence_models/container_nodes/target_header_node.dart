// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

/// Target header - the root node containing imaging instructions for a target.
/// Each target acts as an independent root in the sequence tree.
/// Provides rich display with coordinates, altitude plot, and progress tracking.
class TargetHeaderNode extends SequenceNode {
  final String targetName;
  final double raHours;
  final double decDegrees;
  final double? rotation;

  /// User priority used by scheduler scoring; higher values are more important.
  final int priority;
  final double? minAltitude;
  final double? maxAltitude;
  final DateTime? startAfter;
  final DateTime? endBefore;
  final MosaicPanelInfo? mosaicPanel;

  /// Optional per-target integration budget. `null` =
  /// no budget enforcement (current behaviour). When set, the
  /// TargetHeader runtime returns Success the moment the budget is met
  /// and the dashboard shows live per-filter progress bars.
  final IntegrationBudget? integrationBudget;

  /// Wait condition: target waits until this becomes true
  /// before imaging children. When `null` *and* none of the legacy
  /// `startAfter` / `minAltitude` fields are set, the target starts
  /// immediately.
  final TargetTrigger? startWhen;

  /// Stop condition: target ends as soon as this becomes true.
  /// When `null` *and* none of the legacy `endBefore` / `maxAltitude`
  /// fields are set, the target runs to natural completion of its
  /// children.
  final TargetTrigger? endWhen;

  /// How often (seconds) the runtime polls `startWhen` /
  /// `endWhen`. Default 30s.
  final int triggerPollIntervalSecs;

  /// Brightness tier hint consulted by the TargetScheduler's
  /// adaptive-swap logic. `null` lets the scheduler infer the tier (or
  /// default to [BrightnessTier.medium]). Pinned values:
  /// [BrightnessTier.faint] for galaxies / faint nebulae,
  /// [BrightnessTier.medium] for bright galaxies / dim nebulae,
  /// [BrightnessTier.bright] for planetary nebulae / open clusters.
  final BrightnessTier? brightnessTierHint;

  /// DB `targets.id` this header images, set when the sequence is generated
  /// from a known catalog/library target (the live scheduler populates it
  /// from the `SchedulerCandidate`). The frame-registration path walks the
  /// tree to this id so captured frames are attributed to the correct
  /// `targets` row and per-target integration goals can complete; without it
  /// frames register with `target_id=NULL` and no goal ever closes.
  ///
  /// RUNTIME-ONLY: deliberately NOT serialized (scheduler sequences are
  /// dispatched in-memory and never saved) and NOT sent to the Rust executor;
  /// it exists purely for Dart-side frame attribution. `null` for ad-hoc /
  /// manual sequences with no backing target row (frames stay unattributed,
  /// which is the honest result).
  final int? catalogTargetId;

  TargetHeaderNode({
    super.id,
    super.name = 'Target',
    super.isEnabled,
    super.childIds,
    super.parentId,
    super.orderIndex,
    super.comment,
    required this.targetName,
    required this.raHours,
    required this.decDegrees,
    this.rotation,
    this.priority = 0,
    this.minAltitude,
    this.maxAltitude,
    this.startAfter,
    this.endBefore,
    this.mosaicPanel,
    this.integrationBudget,
    this.startWhen,
    this.endWhen,
    this.triggerPollIntervalSecs = 30,
    this.brightnessTierHint,
    this.catalogTargetId,
  });

  /// Get display name including mosaic panel info if applicable
  String get displayName {
    if (mosaicPanel != null) {
      return '$targetName (${mosaicPanel!.displayLabel})';
    }
    return targetName;
  }

  /// Whether a run records this target's frames under the `targets` row [id]
  /// called [name]: the row the node carries, or for a node without one, the
  /// row its name finds (trimmed, any case: `TargetsDao.findOrCreateByName`).
  bool imagesTargetRow({required int id, required String name}) =>
      catalogTargetId != null
      ? catalogTargetId == id
      : targetName.trim().toLowerCase() == name.trim().toLowerCase();

  bool get hasTimeConstraints => startAfter != null || endBefore != null;

  bool get hasAltitudeConstraints => minAltitude != null || maxAltitude != null;

  /// True iff the integration budget is configured and
  /// will actually enforce a cap. Used by UI to gate the "Budget" panel.
  bool get hasActiveIntegrationBudget =>
      integrationBudget != null && integrationBudget!.isActive;

  /// True iff this target has an explicit start/end crossing
  /// configured. Used by the Targets tab to render the "Imaging window:
  /// HH:MM – HH:MM" row.
  bool get hasCrossingTriggers => startWhen != null || endWhen != null;

  /// One-line label describing the imaging window in human
  /// terms ("starts when altitude ≥ 35°, ends when altitude ≤ 30°").
  /// Returns `null` when no triggers are set. The dashboard / Targets
  /// tab uses this to render a friendly row without re-deriving labels.
  String? get crossingWindowLabel {
    if (startWhen == null && endWhen == null) return null;
    final parts = <String>[];
    if (startWhen != null) parts.add('starts when ${startWhen!.label}');
    if (endWhen != null) parts.add('ends when ${endWhen!.label}');
    return parts.join(' · ');
  }

  /// Whether the node still has the (0h, +0°) it is born with: the node has
  /// no nullable coordinate to mean "no pointing chosen yet", and that point
  /// in Pisces is in range, so every surface and check treats the exact
  /// origin as unset. A deliberate origin pointing reads as unset as well;
  /// nudging either value by the ten-thousandth of a unit the coordinate
  /// editor exposes claims it back. The Rust run-time check
  /// (`instructions/gating.rs`) uses the same rule.
  bool get coordinatesUnset => raHours == 0 && decDegrees == 0;

  @override
  NodeKind<TargetHeaderNode> get kind => NodeKinds.targetHeader;

  @override
  TargetHeaderNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? targetName,
    double? raHours,
    double? decDegrees,
    double? rotation,
    int? priority,
    double? minAltitude,
    double? maxAltitude,
    DateTime? startAfter,
    DateTime? endBefore,
    MosaicPanelInfo? mosaicPanel,
    IntegrationBudget? integrationBudget,
    TargetTrigger? startWhen,
    TargetTrigger? endWhen,
    int? triggerPollIntervalSecs,
    BrightnessTier? brightnessTierHint,
    int? catalogTargetId,
    // A null argument keeps the field; these set it back to null.
    bool clearStartAfter = false,
    bool clearEndBefore = false,
    bool clearIntegrationBudget = false,
  }) {
    return TargetHeaderNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      targetName: targetName ?? this.targetName,
      raHours: raHours ?? this.raHours,
      decDegrees: decDegrees ?? this.decDegrees,
      rotation: rotation ?? this.rotation,
      priority: priority ?? this.priority,
      minAltitude: minAltitude ?? this.minAltitude,
      maxAltitude: maxAltitude ?? this.maxAltitude,
      startAfter: clearStartAfter ? null : (startAfter ?? this.startAfter),
      endBefore: clearEndBefore ? null : (endBefore ?? this.endBefore),
      mosaicPanel: mosaicPanel ?? this.mosaicPanel,
      integrationBudget: clearIntegrationBudget
          ? null
          : (integrationBudget ?? this.integrationBudget),
      startWhen: startWhen ?? this.startWhen,
      endWhen: endWhen ?? this.endWhen,
      triggerPollIntervalSecs:
          triggerPollIntervalSecs ?? this.triggerPollIntervalSecs,
      brightnessTierHint: brightnessTierHint ?? this.brightnessTierHint,
      catalogTargetId: catalogTargetId ?? this.catalogTargetId,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    targetName,
    raHours,
    decDegrees,
    rotation,
    priority,
    minAltitude,
    maxAltitude,
    startAfter,
    endBefore,
    mosaicPanel,
    integrationBudget,
    startWhen,
    endWhen,
    triggerPollIntervalSecs,
    brightnessTierHint,
    catalogTargetId,
  ];
}

final _targetName = NodeField<TargetHeaderNode, String>(
  'targetName',
  (n) => n.targetName,
  FieldCodec.text,
  requiredIn: {NodeStore.document},
);

final _targetRa = NodeField<TargetHeaderNode, double>(
  'raHours',
  (n) => n.raHours,
  FieldCodec.real,
  requiredIn: {NodeStore.document},
);

final _targetDec = NodeField<TargetHeaderNode, double>(
  'decDegrees',
  (n) => n.decDegrees,
  FieldCodec.real,
  requiredIn: {NodeStore.document},
);

final _targetRotation = NodeField<TargetHeaderNode, double?>(
  'rotation',
  (n) => n.rotation,
  FieldCodec.optionalReal,
);

final _targetPriority = NodeField<TargetHeaderNode, int>(
  'priority',
  (n) => n.priority,
  FieldCodec.integer,
);

final _targetMinAltitude = NodeField<TargetHeaderNode, double?>(
  'minAltitude',
  (n) => n.minAltitude,
  FieldCodec.optionalReal,
);

final _targetMaxAltitude = NodeField<TargetHeaderNode, double?>(
  'maxAltitude',
  (n) => n.maxAltitude,
  FieldCodec.optionalReal,
);

final _targetStartAfter = NodeField<TargetHeaderNode, DateTime?>(
  'startAfter',
  (n) => n.startAfter,
  FieldCodec.instant,
);

final _targetEndBefore = NodeField<TargetHeaderNode, DateTime?>(
  'endBefore',
  (n) => n.endBefore,
  FieldCodec.instant,
);

final _targetMosaicPanel = NodeField<TargetHeaderNode, MosaicPanelInfo?>(
  'mosaicPanel',
  (n) => n.mosaicPanel,
  FieldCodec.json((p) => p!.toJson(), MosaicPanelInfo.fromJson),
);

final _targetBudget = NodeField<TargetHeaderNode, IntegrationBudget?>(
  'integrationBudget',
  (n) => n.integrationBudget,
  FieldCodec.json((b) => b!.toJson(), IntegrationBudget.fromJson),
  omitWhenNull: true,
);

final _targetStartWhen = NodeField<TargetHeaderNode, TargetTrigger?>(
  'startWhen',
  (n) => n.startWhen,
  FieldCodec.json((t) => t!.toJson(), TargetTrigger.fromJson),
  omitWhenNull: true,
);

final _targetEndWhen = NodeField<TargetHeaderNode, TargetTrigger?>(
  'endWhen',
  (n) => n.endWhen,
  FieldCodec.json((t) => t!.toJson(), TargetTrigger.fromJson),
  omitWhenNull: true,
);

final _targetBrightnessTier = NodeField<TargetHeaderNode, BrightnessTier?>(
  'brightnessTierHint',
  (n) => n.brightnessTierHint,
  FieldCodec.optionalNamed(BrightnessTier.values),
  omitWhenNull: true,
);

final _targetPollSecs = NodeField<TargetHeaderNode, int>(
  'triggerPollIntervalSecs',
  (n) => n.triggerPollIntervalSecs,
  FieldCodec.integer,
);

final _targetHeaderKind = NodeKind<TargetHeaderNode>(
  wireName: 'TargetHeader',
  legacyNames: const ['targetGroup'],
  icon: 'target',
  category: NodeCategory.target,
  timed: false,
  autoName: (node) => node.displayName,
  isContainer: true,
  create: () => TargetHeaderNode(targetName: '', raHours: 0, decDegrees: 0),
  fields: [
    _targetName,
    _targetRa,
    _targetDec,
    _targetRotation,
    _targetPriority,
    _targetMinAltitude,
    _targetMaxAltitude,
    _targetStartAfter,
    _targetEndBefore,
    _targetMosaicPanel,
    _targetBudget,
    _targetStartWhen,
    _targetEndWhen,
    _targetPollSecs,
    _targetBrightnessTier,
  ],
  build: (v) => TargetHeaderNode(
    targetName: v(_targetName),
    raHours: v(_targetRa),
    decDegrees: v(_targetDec),
    rotation: v(_targetRotation),
    priority: v(_targetPriority),
    minAltitude: v(_targetMinAltitude),
    maxAltitude: v(_targetMaxAltitude),
    startAfter: v(_targetStartAfter),
    endBefore: v(_targetEndBefore),
    mosaicPanel: v(_targetMosaicPanel),
    integrationBudget: v(_targetBudget),
    startWhen: v(_targetStartWhen),
    endWhen: v(_targetEndWhen),
    triggerPollIntervalSecs: v(_targetPollSecs),
    brightnessTierHint: v(_targetBrightnessTier),
  ),
  describe: (n) => 'Target "${n.targetName}"',
  diff: [
    NodeDiffLine.of(_targetName, 'Target name'),
    NodeDiffLine.of(_targetRa, 'RA (hours)', (v) => v.toStringAsFixed(4)),
    NodeDiffLine.of(_targetDec, 'Dec (degrees)', (v) => v.toStringAsFixed(4)),
    NodeDiffLine.of(
      _targetRotation,
      'Rotation',
      (v) => v?.toStringAsFixed(2) ?? '(none)',
    ),
    NodeDiffLine.of(_targetPriority, 'Priority'),
    NodeDiffLine.of(
      _targetMinAltitude,
      'Min altitude',
      (v) => v?.toStringAsFixed(0) ?? '(none)',
    ),
    NodeDiffLine.of(
      _targetMaxAltitude,
      'Max altitude',
      (v) => v?.toStringAsFixed(0) ?? '(none)',
    ),
    NodeDiffLine.summary(
      'Integration budget',
      (n) => n.integrationBudget == null ? '(none)' : 'set',
    ),
    NodeDiffLine.of(
      _targetBrightnessTier,
      'Brightness tier',
      (v) => v?.name ?? '(none)',
    ),
  ],
);
