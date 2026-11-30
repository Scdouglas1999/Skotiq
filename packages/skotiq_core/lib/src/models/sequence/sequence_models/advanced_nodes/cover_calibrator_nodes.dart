// ignore_for_file: invalid_annotation_target

part of '../../sequence_models.dart';

/// Open cover instruction - opens a motorized dust cover / flat panel cover
class OpenCoverNode extends SequenceNode {
  final int timeoutSecs;

  OpenCoverNode({
    super.id,
    super.name = 'Open Cover',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.timeoutSecs = 60,
  });

  @override
  NodeKind<OpenCoverNode> get kind => NodeKinds.openCover;

  @override
  OpenCoverNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? timeoutSecs,
  }) {
    return OpenCoverNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
    );
  }

  @override
  List<Object?> get props => [...super.props, timeoutSecs];
}

/// Close cover instruction - closes a motorized dust cover / flat panel cover
class CloseCoverNode extends SequenceNode {
  final int timeoutSecs;

  CloseCoverNode({
    super.id,
    super.name = 'Close Cover',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.timeoutSecs = 60,
  });

  @override
  NodeKind<CloseCoverNode> get kind => NodeKinds.closeCover;

  @override
  CloseCoverNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? timeoutSecs,
  }) {
    return CloseCoverNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
    );
  }

  @override
  List<Object?> get props => [...super.props, timeoutSecs];
}

/// Calibrator on instruction - turns on flat panel at specified brightness
class CalibratorOnNode extends SequenceNode {
  final int brightness;
  final int timeoutSecs;

  CalibratorOnNode({
    super.id,
    super.name = 'Calibrator On',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.brightness = 128,
    this.timeoutSecs = 30,
  });

  @override
  NodeKind<CalibratorOnNode> get kind => NodeKinds.calibratorOn;

  @override
  CalibratorOnNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? brightness,
    int? timeoutSecs,
  }) {
    return CalibratorOnNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      brightness: brightness ?? this.brightness,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
    );
  }

  @override
  List<Object?> get props => [...super.props, brightness, timeoutSecs];
}

/// Calibrator off instruction - turns off flat panel light
class CalibratorOffNode extends SequenceNode {
  final int timeoutSecs;

  CalibratorOffNode({
    super.id,
    super.name = 'Calibrator Off',
    super.isEnabled,
    super.childIds = const [],
    super.parentId,
    super.orderIndex,
    super.comment,
    this.timeoutSecs = 30,
  });

  @override
  NodeKind<CalibratorOffNode> get kind => NodeKinds.calibratorOff;

  @override
  CalibratorOffNode copyWith({
    String? id,
    String? name,
    bool? isEnabled,
    List<String>? childIds,
    String? parentId,
    int? orderIndex,
    String? comment,
    int? timeoutSecs,
  }) {
    return CalibratorOffNode(
      id: id ?? this.id,
      name: name ?? this.name,
      isEnabled: isEnabled ?? this.isEnabled,
      childIds: childIds ?? this.childIds,
      parentId: parentId ?? this.parentId,
      orderIndex: orderIndex ?? this.orderIndex,
      comment: comment ?? this.comment,
      timeoutSecs: timeoutSecs ?? this.timeoutSecs,
    );
  }

  @override
  List<Object?> get props => [...super.props, timeoutSecs];
}

// TargetScheduler — dynamic target picker

/// Brightness tier hint mirrored from
/// `crate::scheduling::adaptive_swap::BrightnessTier`. Used by
/// [TargetSchedulerNode]'s adaptive-swap logic to decide whether the
/// currently-running target's tier still accepts the live sky-conditions
/// score.

final _openCoverTimeout = NodeField<OpenCoverNode, int>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.integer,
);

final _openCoverKind = NodeKind<OpenCoverNode>(
  wireName: 'OpenCover',
  legacyNames: const ['openCover', 'open_cover'],
  icon: 'door-open',
  category: NodeCategory.instruction,
  timed: false,
  requiredDevices: const {DeviceType.coverCalibrator},
  create: OpenCoverNode.new,
  fields: [_openCoverTimeout],
  build: (v) => OpenCoverNode(timeoutSecs: v(_openCoverTimeout)),
  describe: (n) => 'Open dust cover',
);

final _closeCoverTimeout = NodeField<CloseCoverNode, int>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.integer,
);

final _closeCoverKind = NodeKind<CloseCoverNode>(
  wireName: 'CloseCover',
  legacyNames: const ['closeCover', 'close_cover'],
  icon: 'door-closed',
  category: NodeCategory.instruction,
  timed: false,
  requiredDevices: const {DeviceType.coverCalibrator},
  create: CloseCoverNode.new,
  fields: [_closeCoverTimeout],
  build: (v) => CloseCoverNode(timeoutSecs: v(_closeCoverTimeout)),
  describe: (n) => 'Close dust cover',
);

final _calibratorBrightness = NodeField<CalibratorOnNode, int>(
  'brightness',
  (n) => n.brightness,
  FieldCodec.integer,
);

final _calibratorOnTimeout = NodeField<CalibratorOnNode, int>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.integer,
);

final _calibratorOnKind = NodeKind<CalibratorOnNode>(
  wireName: 'CalibratorOn',
  legacyNames: const ['calibratorOn', 'calibrator_on'],
  icon: 'lightbulb',
  category: NodeCategory.instruction,
  timed: false,
  requiredDevices: const {DeviceType.coverCalibrator},
  create: CalibratorOnNode.new,
  fields: [_calibratorBrightness, _calibratorOnTimeout],
  build: (v) => CalibratorOnNode(
    brightness: v(_calibratorBrightness),
    timeoutSecs: v(_calibratorOnTimeout),
  ),
  describe: (n) => 'Calibrator on',
);

final _calibratorOffTimeout = NodeField<CalibratorOffNode, int>(
  'timeoutSecs',
  (n) => n.timeoutSecs,
  FieldCodec.integer,
);

final _calibratorOffKind = NodeKind<CalibratorOffNode>(
  wireName: 'CalibratorOff',
  legacyNames: const ['calibratorOff', 'calibrator_off'],
  icon: 'lightbulb-off',
  category: NodeCategory.instruction,
  timed: false,
  requiredDevices: const {DeviceType.coverCalibrator},
  create: CalibratorOffNode.new,
  fields: [_calibratorOffTimeout],
  build: (v) => CalibratorOffNode(timeoutSecs: v(_calibratorOffTimeout)),
  describe: (n) => 'Calibrator off',
);
