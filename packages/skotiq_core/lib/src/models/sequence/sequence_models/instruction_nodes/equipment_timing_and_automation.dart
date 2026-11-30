// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

class FilterChangeNode extends SequenceNode {
  final String filterName;
  final int? filterPosition;

  FilterChangeNode({
    super.id,
    super.name = 'Change Filter',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    required this.filterName,
    this.filterPosition,
  });

  @override
  NodeKind<FilterChangeNode> get kind => NodeKinds.filterChange;

  @override
  FilterChangeNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? filterName,
    int? filterPosition,
  }) {
    return FilterChangeNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      filterName: filterName ?? this.filterName,
      filterPosition: filterPosition ?? this.filterPosition,
    );
  }

  @override
  List<Object?> get props => [...super.props, filterName, filterPosition];
}

class CoolCameraNode extends SequenceNode {
  final double targetTemp;
  final double? durationMins;

  CoolCameraNode({
    super.id,
    super.name = 'Cool Camera',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.targetTemp = -10.0,
    this.durationMins = 10.0,
  });

  @override
  NodeKind<CoolCameraNode> get kind => NodeKinds.coolCamera;

  @override
  CoolCameraNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? targetTemp,
    double? durationMins,
  }) {
    return CoolCameraNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      targetTemp: targetTemp ?? this.targetTemp,
      durationMins: durationMins ?? this.durationMins,
    );
  }

  @override
  List<Object?> get props => [...super.props, targetTemp, durationMins];
}

class WarmCameraNode extends SequenceNode {
  final double ratePerMin;
  final double targetTemp;

  WarmCameraNode({
    super.id,
    super.name = 'Warm Camera',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.ratePerMin = 2.0,
    this.targetTemp = 20.0,
  });

  @override
  NodeKind<WarmCameraNode> get kind => NodeKinds.warmCamera;

  @override
  WarmCameraNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? ratePerMin,
    double? targetTemp,
  }) {
    return WarmCameraNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      ratePerMin: ratePerMin ?? this.ratePerMin,
      targetTemp: targetTemp ?? this.targetTemp,
    );
  }

  @override
  List<Object?> get props => [...super.props, ratePerMin, targetTemp];
}

class RotatorNode extends SequenceNode {
  final double targetAngle;
  final bool relative;

  RotatorNode({
    super.id,
    super.name = 'Move Rotator',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.targetAngle = 0.0,
    this.relative = false,
  });

  @override
  NodeKind<RotatorNode> get kind => NodeKinds.rotator;

  @override
  RotatorNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? targetAngle,
    bool? relative,
  }) {
    return RotatorNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      targetAngle: targetAngle ?? this.targetAngle,
      relative: relative ?? this.relative,
    );
  }

  @override
  List<Object?> get props => [...super.props, targetAngle, relative];
}

class ParkNode extends SequenceNode {
  ParkNode({
    super.id,
    super.name = 'Park Mount',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
  });

  @override
  NodeKind<ParkNode> get kind => NodeKinds.park;

  @override
  ParkNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
  }) {
    return ParkNode(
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

class UnparkNode extends SequenceNode {
  UnparkNode({
    super.id,
    super.name = 'Unpark Mount',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
  });

  @override
  NodeKind<UnparkNode> get kind => NodeKinds.unpark;

  @override
  UnparkNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
  }) {
    return UnparkNode(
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

/// Home mount instruction: sends the mount to its mechanical home position.
///
/// Homing is not parking. The mount is left unparked and tracking is left as
/// the driver reports it; a parked mount fails the node instead of being
/// unparked behind the operator's back.
class HomeMountNode extends SequenceNode {
  HomeMountNode({
    super.id,
    super.name = 'Home mount',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
  });

  @override
  NodeKind<HomeMountNode> get kind => NodeKinds.homeMount;

  @override
  HomeMountNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
  }) {
    return HomeMountNode(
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

class WaitTimeNode extends SequenceNode {
  final DateTime? waitUntil;
  final TwilightType? waitForTwilight;

  WaitTimeNode({
    super.id,
    super.name = 'Wait for Time',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.waitUntil,
    this.waitForTwilight,
  });

  @override
  NodeKind<WaitTimeNode> get kind => NodeKinds.waitTime;

  @override
  WaitTimeNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    DateTime? waitUntil,
    TwilightType? waitForTwilight,
    bool clearWaitForTwilight = false,
    bool clearWaitUntil = false,
  }) {
    return WaitTimeNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      waitUntil: clearWaitUntil ? null : (waitUntil ?? this.waitUntil),
      waitForTwilight: clearWaitForTwilight
          ? null
          : (waitForTwilight ?? this.waitForTwilight),
    );
  }

  @override
  List<Object?> get props => [...super.props, waitUntil, waitForTwilight];
}

class DelayNode extends SequenceNode {
  final double seconds;

  DelayNode({
    super.id,
    super.name = 'Delay',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.seconds = 5.0,
  });

  @override
  NodeKind<DelayNode> get kind => NodeKinds.delay;

  @override
  DelayNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    double? seconds,
  }) {
    return DelayNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      seconds: seconds ?? this.seconds,
    );
  }

  @override
  List<Object?> get props => [...super.props, seconds];
}

class NotificationNode extends SequenceNode {
  final String title;
  final String message;
  final NotificationLevel level;

  /// Explicit transport override for this node only.
  ///
  /// When non-null, the executor's NotificationNode dispatcher hands this
  /// list to `NotificationRouter.routeNotificationNode(explicitTransports:)`
  /// which bypasses the matrix's `custom` rule. When null (legacy), the
  /// node inherits the matrix's `custom` transports.
  final List<NotificationTransportKind>? explicitTransports;

  NotificationNode({
    super.id,
    super.name = 'Send Notification',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.title = '',
    this.message = '',
    this.level = NotificationLevel.info,
    this.explicitTransports,
  });

  @override
  NodeKind<NotificationNode> get kind => NodeKinds.notification;

  /// `copyWith` for `explicitTransports` uses plain keep-or-replace
  /// semantics:
  ///   * leave alone     → pass nothing (or `null`)
  ///   * set to a value  → pass the new list
  ///   * clear to default → pass `clearExplicitTransports: true`
  ///
  /// `clearExplicitTransports` wins over `explicitTransports` and nulls the
  /// field back to the matrix-default, so the editor's "use defaults" reset
  /// is a single `copyWith` call rather than a hand-rebuilt node.
  @override
  NotificationNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? title,
    String? message,
    NotificationLevel? level,
    List<NotificationTransportKind>? explicitTransports,
    bool clearExplicitTransports = false,
  }) {
    return NotificationNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      title: title ?? this.title,
      message: message ?? this.message,
      level: level ?? this.level,
      explicitTransports: clearExplicitTransports
          ? null
          : (explicitTransports ?? this.explicitTransports),
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    title,
    message,
    level,
    explicitTransports,
  ];
}

class ScriptNode extends SequenceNode {
  final String scriptPath;
  final List<String> arguments;
  final int? timeoutSecs;

  ScriptNode({
    super.id,
    super.name = 'Run Script',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.scriptPath = '',
    this.arguments = const [],
    this.timeoutSecs,
  });

  /// The timeout the run applies: the step's own, else the native default.
  int get effectiveTimeoutSecs => timeoutSecs ?? nativeScriptTimeoutSecs;

  @override
  NodeKind<ScriptNode> get kind => NodeKinds.script;

  @override
  ScriptNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    String? scriptPath,
    List<String>? arguments,
    int? timeoutSecs,
  }) {
    return ScriptNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      scriptPath: scriptPath ?? this.scriptPath,
      arguments: arguments ?? this.arguments,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    scriptPath,
    arguments,
    timeoutSecs,
  ];
}

final _filterName = NodeField<FilterChangeNode, String>(
  'filterName',
  (n) => n.filterName,
  FieldCodec.text,
);

final _filterPosition = NodeField<FilterChangeNode, int?>(
  'filterPosition',
  (n) => n.filterPosition,
  FieldCodec.optionalInteger,
);

final _filterChangeKind = NodeKind<FilterChangeNode>(
  wireName: 'ChangeFilter',
  legacyNames: const ['filterChange'],
  icon: 'circle',
  category: NodeCategory.instruction,
  timed: true,
  filters: (node) => [node.filterName],
  renameFilter: (node, rename) => rename(node.filterName) == node.filterName
      ? node
      : FilterChangeNode(
          id: node.id,
          name: node.name,
          isEnabled: node.isEnabled,
          childIds: node.childIds,
          parentId: node.parentId,
          orderIndex: node.orderIndex,
          comment: node.comment,
          filterName: rename(node.filterName),
        ),
  autoName: (node) =>
      node.filterName.trim().isEmpty ? '' : 'Filter: ${node.filterName}',
  requiredDevices: const {DeviceType.filterWheel},
  create: () => FilterChangeNode(filterName: ''),
  fields: [_filterName, _filterPosition],
  build: (v) => FilterChangeNode(
    filterName: v(_filterName),
    filterPosition: v(_filterPosition),
  ),
  describe: (n) => 'Filter change → ${n.filterName}',
  diff: [
    NodeDiffLine.of(_filterName, 'Filter name'),
    NodeDiffLine.of(
      _filterPosition,
      'Filter position',
      (v) => v?.toString() ?? '(by name)',
    ),
  ],
);

final _coolTarget = NodeField<CoolCameraNode, double>(
  'targetTemp',
  (n) => n.targetTemp,
  FieldCodec.real,
);

final _coolMinutes = NodeField<CoolCameraNode, double?>(
  'durationMins',
  (n) => n.durationMins,
  FieldCodec.optionalReal,
);

final _coolCameraKind = NodeKind<CoolCameraNode>(
  wireName: 'CoolCamera',
  legacyNames: const ['coolCamera'],
  icon: 'snowflake',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.camera},
  stage: NodeStage.prepare,
  create: CoolCameraNode.new,
  fields: [_coolTarget, _coolMinutes],
  build: (v) =>
      CoolCameraNode(targetTemp: v(_coolTarget), durationMins: v(_coolMinutes)),
  describe: (n) => 'Cool camera → ${n.targetTemp}C',
  diff: [
    NodeDiffLine.of(_coolTarget, 'Target temp', (v) => '${v}C'),
    NodeDiffLine.of(_coolMinutes, 'Duration (min)'),
  ],
);

final _warmRate = NodeField<WarmCameraNode, double>(
  'ratePerMin',
  (n) => n.ratePerMin,
  FieldCodec.real,
);

final _warmTarget = NodeField<WarmCameraNode, double>(
  'targetTemp',
  (n) => n.targetTemp,
  FieldCodec.real,
);

final _warmCameraKind = NodeKind<WarmCameraNode>(
  wireName: 'WarmCamera',
  legacyNames: const ['warmCamera'],
  icon: 'flame',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.camera},
  create: WarmCameraNode.new,
  fields: [_warmRate, _warmTarget],
  build: (v) =>
      WarmCameraNode(ratePerMin: v(_warmRate), targetTemp: v(_warmTarget)),
  describe: (n) => 'Warm camera → ${n.targetTemp}C',
  diff: [
    NodeDiffLine.of(_warmRate, 'Rate (C/min)'),
    NodeDiffLine.of(_warmTarget, 'Target temp', (v) => '${v}C'),
  ],
);

final _rotatorAngle = NodeField<RotatorNode, double>(
  'targetAngle',
  (n) => n.targetAngle,
  FieldCodec.real,
);

final _rotatorRelative = NodeField<RotatorNode, bool>(
  'relative',
  (n) => n.relative,
  FieldCodec.flag,
);

final _rotatorKind = NodeKind<RotatorNode>(
  wireName: 'MoveRotator',
  legacyNames: const ['rotator'],
  icon: 'rotate-cw',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.rotator},
  stage: NodeStage.prepare,
  create: RotatorNode.new,
  fields: [_rotatorAngle, _rotatorRelative],
  build: (v) =>
      RotatorNode(targetAngle: v(_rotatorAngle), relative: v(_rotatorRelative)),
  describe: (n) => 'Rotate to ${n.targetAngle}°',
  diff: [
    NodeDiffLine.of(_rotatorAngle, 'Target angle', (v) => '$v°'),
    NodeDiffLine.of(_rotatorRelative, 'Relative'),
  ],
);

final _parkKind = NodeKind<ParkNode>(
  wireName: 'Park',
  legacyNames: const ['park'],
  icon: 'parking-circle',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.mount},
  activity: NodeActivity.slew,
  create: ParkNode.new,
  fields: const [],
  build: (v) => ParkNode(),
  describe: (n) => 'Park mount',
);

final _unparkKind = NodeKind<UnparkNode>(
  wireName: 'Unpark',
  legacyNames: const ['unpark'],
  icon: 'unlock',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.mount},
  stage: NodeStage.aim,
  activity: NodeActivity.slew,
  create: UnparkNode.new,
  fields: const [],
  build: (v) => UnparkNode(),
  describe: (n) => 'Unpark mount',
);

final _homeMountKind = NodeKind<HomeMountNode>(
  wireName: 'HomeMount',
  legacyNames: const ['homemount', 'homeMount'],
  icon: 'home',
  category: NodeCategory.instruction,
  timed: true,
  requiredDevices: const {DeviceType.mount},
  activity: NodeActivity.slew,
  create: HomeMountNode.new,
  fields: const [],
  build: (v) => HomeMountNode(),
  describe: (n) => 'Home mount',
);

final _waitUntil = NodeField<WaitTimeNode, DateTime?>(
  'waitUntil',
  (n) => n.waitUntil,
  FieldCodec.instant,
);

final _waitTwilight = NodeField<WaitTimeNode, TwilightType?>(
  'waitForTwilight',
  (n) => n.waitForTwilight,
  FieldCodec.optionalNamed(TwilightType.values),
);

final _waitTimeKind = NodeKind<WaitTimeNode>(
  wireName: 'WaitForTime',
  legacyNames: const ['waitTime'],
  icon: 'clock',
  category: NodeCategory.instruction,
  timed: true,
  create: WaitTimeNode.new,
  fields: [_waitUntil, _waitTwilight],
  build: (v) =>
      WaitTimeNode(waitUntil: v(_waitUntil), waitForTwilight: v(_waitTwilight)),
  describe: (n) {
    if (n.waitUntil != null) {
      return 'Wait until ${n.waitUntil!.toIso8601String()}';
    }
    if (n.waitForTwilight != null) {
      return 'Wait for ${n.waitForTwilight!.name} twilight';
    }
    return 'Wait';
  },
  diff: [
    NodeDiffLine.of(
      _waitUntil,
      'Wait until',
      (v) => v?.toIso8601String() ?? '(none)',
    ),
    NodeDiffLine.of(
      _waitTwilight,
      'Wait for twilight',
      (v) => v?.name ?? '(none)',
    ),
  ],
);

final _delaySeconds = NodeField<DelayNode, double>(
  'seconds',
  (n) => n.seconds,
  FieldCodec.real,
);

final _delayKind = NodeKind<DelayNode>(
  wireName: 'Delay',
  legacyNames: const ['delay'],
  icon: 'timer',
  category: NodeCategory.instruction,
  timed: true,
  create: DelayNode.new,
  fields: [_delaySeconds],
  build: (v) => DelayNode(seconds: v(_delaySeconds)),
  describe: (n) => 'Delay ${n.seconds}s',
  diff: [NodeDiffLine.of(_delaySeconds, 'Seconds')],
);

final FieldCodec<List<NotificationTransportKind>?> _transportsCodec =
    FieldCodec.custom(
      encode: (transports, store) =>
          transports?.map((t) => t.storageKey).toList(),
      decode: (raw, store) => explicitTransportsFromWire(raw),
    );

final _notifyTitle = NodeField<NotificationNode, String>(
  'title',
  (n) => n.title,
  FieldCodec.text,
);

final _notifyMessage = NodeField<NotificationNode, String>(
  'message',
  (n) => n.message,
  FieldCodec.text,
);

final _notifyLevel = NodeField<NotificationNode, NotificationLevel>(
  'level',
  (n) => n.level,
  FieldCodec.named(NotificationLevel.values),
);

final _notifyTransports =
    NodeField<NotificationNode, List<NotificationTransportKind>?>(
      'explicitTransports',
      (n) => n.explicitTransports,
      _transportsCodec,
      omitWhenNull: true,
    );

final _notificationKind = NodeKind<NotificationNode>(
  wireName: 'Notification',
  legacyNames: const ['notification'],
  icon: 'bell',
  category: NodeCategory.instruction,
  timed: false,
  create: NotificationNode.new,
  fields: [_notifyTitle, _notifyMessage, _notifyLevel, _notifyTransports],
  build: (v) => NotificationNode(
    title: v(_notifyTitle),
    message: v(_notifyMessage),
    level: v(_notifyLevel),
    explicitTransports: v(_notifyTransports),
  ),
  describe: (n) => 'Notification "${n.title}"',
  diff: [
    NodeDiffLine.of(_notifyTitle, 'Title'),
    NodeDiffLine.of(_notifyMessage, 'Message'),
    NodeDiffLine.of(_notifyLevel, 'Level', (v) => v.name),
  ],
);

final _scriptPath = NodeField<ScriptNode, String>(
  'scriptPath',
  (n) => n.scriptPath,
  FieldCodec.text,
);

final _scriptArguments = NodeField<ScriptNode, List<String>>(
  'arguments',
  (n) => n.arguments,
  FieldCodec.texts,
);

final _scriptTimeout = NodeField<ScriptNode, int?>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.optionalInteger,
);

final _scriptKind = NodeKind<ScriptNode>(
  wireName: 'RunScript',
  legacyNames: const ['script'],
  icon: 'code',
  category: NodeCategory.instruction,
  timed: true,
  create: ScriptNode.new,
  fields: [_scriptPath, _scriptArguments, _scriptTimeout],
  build: (v) => ScriptNode(
    scriptPath: v(_scriptPath),
    arguments: v(_scriptArguments),
    timeoutSecs: v(_scriptTimeout),
  ),
  describe: (n) => 'Script ${n.scriptPath}',
  diff: [
    NodeDiffLine.of(_scriptPath, 'Script path'),
    NodeDiffLine.of(_scriptTimeout, 'Timeout (s)'),
  ],
);
