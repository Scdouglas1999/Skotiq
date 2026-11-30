// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

class LoopNode extends SequenceNode {
  final LoopConditionType conditionType;
  final int? repeatCount;
  final DateTime? repeatUntil;
  final double? repeatUntilAltitude;

  /// Target total integration time in seconds for [LoopConditionType.integrationTime]
  final double? integrationTimeTarget;

  /// Safety limit for unbounded loops (Forever, WhileDark, etc.).
  /// Caps the maximum number of iterations to prevent runaway loops.
  /// null means no safety limit is set (a validation warning will be shown).
  final int? maxSafetyIterations;

  /// Whether this loop's condition type is unbounded (has no natural termination count).
  bool get isUnbounded =>
      conditionType == LoopConditionType.forever ||
      conditionType == LoopConditionType.whileDark;

  LoopNode({
    super.id,
    super.name = 'Loop',
    super.isEnabled,
    super.childIds,
    super.parentId,
    super.orderIndex,
    super.comment,
    this.conditionType = LoopConditionType.count,
    this.repeatCount = 1,
    this.repeatUntil,
    this.repeatUntilAltitude,
    this.integrationTimeTarget,
    this.maxSafetyIterations,
  });

  @override
  NodeKind<LoopNode> get kind => NodeKinds.loop;

  @override
  LoopNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    LoopConditionType? conditionType,
    int? repeatCount,
    DateTime? repeatUntil,
    double? repeatUntilAltitude,
    double? integrationTimeTarget,
    int? maxSafetyIterations,
  }) {
    return LoopNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      conditionType: conditionType ?? this.conditionType,
      repeatCount: repeatCount ?? this.repeatCount,
      repeatUntil: repeatUntil ?? this.repeatUntil,
      repeatUntilAltitude: repeatUntilAltitude ?? this.repeatUntilAltitude,
      integrationTimeTarget:
          integrationTimeTarget ?? this.integrationTimeTarget,
      maxSafetyIterations: maxSafetyIterations ?? this.maxSafetyIterations,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    conditionType,
    repeatCount,
    repeatUntil,
    repeatUntilAltitude,
    integrationTimeTarget,
    maxSafetyIterations,
  ];
}

/// Parallel node - executes children in parallel
class ParallelNode extends SequenceNode {
  final int? requiredSuccesses;

  ParallelNode({
    super.id,
    super.name = 'Parallel',
    super.isEnabled,
    super.childIds,
    super.parentId,
    super.orderIndex,
    super.comment,
    this.requiredSuccesses,
  });

  @override
  NodeKind<ParallelNode> get kind => NodeKinds.parallel;

  @override
  ParallelNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? requiredSuccesses,
  }) {
    return ParallelNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      requiredSuccesses: requiredSuccesses ?? this.requiredSuccesses,
    );
  }

  @override
  List<Object?> get props => [...super.props, requiredSuccesses];
}

/// Conditional node - executes children only if condition is met
class ConditionalNode extends SequenceNode {
  final ConditionalType conditionType;
  final double? thresholdValue;
  final DateTime? thresholdTime;

  /// Audit C2 — when [conditionType] is [ConditionalType.safetyMonitorSafe]
  /// and the user has multiple safety monitors configured, this names the
  /// specific monitor the conditional branch should consult. `null` =
  /// fall back to the profile-default / aggregated safety state (current
  /// behaviour for single-monitor setups). Ignored for any other
  /// [ConditionalType].
  final String? safetyMonitorId;

  ConditionalNode({
    super.id,
    super.name = 'Conditional',
    super.isEnabled,
    super.childIds,
    super.parentId,
    super.orderIndex,
    super.comment,
    this.conditionType = ConditionalType.always,
    this.thresholdValue,
    this.thresholdTime,
    this.safetyMonitorId,
  });

  @override
  NodeKind<ConditionalNode> get kind => NodeKinds.conditional;

  @override
  ConditionalNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    ConditionalType? conditionType,
    double? thresholdValue,
    DateTime? thresholdTime,
    // Plain `?? this.safetyMonitorId` semantics — omitted or null keeps,
    // non-null replaces. To clear the override back to the aggregated /
    // profile-default safety state, pass `clearSafetyMonitorId: true`,
    // which wins over `safetyMonitorId` and nulls the field.
    String? safetyMonitorId,
    bool clearSafetyMonitorId = false,
  }) {
    return ConditionalNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      conditionType: conditionType ?? this.conditionType,
      thresholdValue: thresholdValue ?? this.thresholdValue,
      thresholdTime: thresholdTime ?? this.thresholdTime,
      safetyMonitorId: clearSafetyMonitorId
          ? null
          : (safetyMonitorId ?? this.safetyMonitorId),
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    conditionType,
    thresholdValue,
    thresholdTime,
    safetyMonitorId,
  ];
}

final _loopCondition = NodeField<LoopNode, LoopConditionType>(
  'conditionType',
  (n) => n.conditionType,
  FieldCodec.named(LoopConditionType.values),
);

final _loopRepeatCount = NodeField<LoopNode, int?>(
  'repeatCount',
  (n) => n.repeatCount,
  FieldCodec.optionalInteger,
  absentIn: {NodeStore.database: 1},
);

final _loopRepeatUntil = NodeField<LoopNode, DateTime?>(
  'repeatUntil',
  (n) => n.repeatUntil,
  FieldCodec.instant,
);

final _loopUntilAltitude = NodeField<LoopNode, double?>(
  'repeatUntilAltitude',
  (n) => n.repeatUntilAltitude,
  FieldCodec.optionalReal,
);

final _loopIntegrationTarget = NodeField<LoopNode, double?>(
  'integrationTimeTarget',
  (n) => n.integrationTimeTarget,
  FieldCodec.optionalReal,
);

final _loopSafetyIterations = NodeField<LoopNode, int?>(
  'maxSafetyIterations',
  (n) => n.maxSafetyIterations,
  FieldCodec.optionalInteger,
);

final _loopKind = NodeKind<LoopNode>(
  wireName: 'Loop',
  legacyNames: const ['loop'],
  icon: 'repeat',
  category: NodeCategory.logic,
  timed: false,
  isContainer: true,
  create: LoopNode.new,
  fields: [
    _loopCondition,
    _loopRepeatCount,
    _loopRepeatUntil,
    _loopUntilAltitude,
    _loopIntegrationTarget,
    _loopSafetyIterations,
  ],
  build: (v) => LoopNode(
    conditionType: v(_loopCondition),
    repeatCount: v(_loopRepeatCount),
    repeatUntil: v(_loopRepeatUntil),
    repeatUntilAltitude: v(_loopUntilAltitude),
    integrationTimeTarget: v(_loopIntegrationTarget),
    maxSafetyIterations: v(_loopSafetyIterations),
  ),
  describe: (n) =>
      n.conditionType == LoopConditionType.count && n.repeatCount != null
      ? 'Loop x${n.repeatCount}'
      : 'Loop (${n.conditionType.name})',
  diff: [
    NodeDiffLine.of(_loopCondition, 'Loop condition', (v) => v.name),
    NodeDiffLine.of(_loopRepeatCount, 'Repeat count', _orNone),
    NodeDiffLine.of(_loopUntilAltitude, 'Repeat until altitude', _orNone),
    NodeDiffLine.of(_loopIntegrationTarget, 'Integration target (s)', _orNone),
  ],
);

final _parallelRequired = NodeField<ParallelNode, int?>(
  'requiredSuccesses',
  (n) => n.requiredSuccesses,
  FieldCodec.optionalInteger,
);

final _parallelKind = NodeKind<ParallelNode>(
  wireName: 'Parallel',
  legacyNames: const ['parallel'],
  icon: 'git-branch',
  category: NodeCategory.logic,
  timed: false,
  isContainer: true,
  create: ParallelNode.new,
  fields: [_parallelRequired],
  build: (v) => ParallelNode(requiredSuccesses: v(_parallelRequired)),
  describe: (n) => 'Parallel',
  diff: [
    NodeDiffLine.of(
      _parallelRequired,
      'Required successes',
      (v) => v?.toString() ?? '(all)',
    ),
  ],
);

final _conditionalType = NodeField<ConditionalNode, ConditionalType>(
  'conditionType',
  (n) => n.conditionType,
  FieldCodec.named(ConditionalType.values),
);

final _conditionalThreshold = NodeField<ConditionalNode, double?>(
  'thresholdValue',
  (n) => n.thresholdValue,
  FieldCodec.optionalReal,
);

final _conditionalTime = NodeField<ConditionalNode, DateTime?>(
  'thresholdTime',
  (n) => n.thresholdTime,
  FieldCodec.instant,
);

final _conditionalMonitor = NodeField<ConditionalNode, String?>(
  'safetyMonitorId',
  (n) => n.safetyMonitorId,
  FieldCodec.optionalText,
);

final _conditionalKind = NodeKind<ConditionalNode>(
  wireName: 'Conditional',
  legacyNames: const ['conditional'],
  icon: 'git-merge',
  category: NodeCategory.logic,
  timed: false,
  isContainer: true,
  create: ConditionalNode.new,
  fields: [
    _conditionalType,
    _conditionalThreshold,
    _conditionalTime,
    _conditionalMonitor,
  ],
  build: (v) => ConditionalNode(
    conditionType: v(_conditionalType),
    thresholdValue: v(_conditionalThreshold),
    thresholdTime: v(_conditionalTime),
    safetyMonitorId: v(_conditionalMonitor),
  ),
  describe: (n) => 'Conditional (${n.conditionType.name})',
  diff: [
    NodeDiffLine.of(_conditionalType, 'Condition', (v) => v.name),
    NodeDiffLine.of(_conditionalThreshold, 'Threshold', _orNone),
    NodeDiffLine.of(_conditionalMonitor, 'Safety monitor', _orDefault),
  ],
);
