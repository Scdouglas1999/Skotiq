part of '../sequence_models.dart';

/// The diff label of an exposure's gain; a sequence diff shows it as the
/// connected camera's sensitivity label ("ISO" for a DSLR).
const exposureGainDiffLabel = 'Gain';

/// Every node type, in palette order. [NodeKind.all] reads this list.
final List<NodeKind> nodeKinds = [
  NodeKinds.targetHeader,
  NodeKinds.loop,
  NodeKinds.parallel,
  NodeKinds.conditional,
  NodeKinds.recovery,
  NodeKinds.instructionSet,
  NodeKinds.targetScheduler,
  NodeKinds.slew,
  NodeKinds.center,
  NodeKinds.exposure,
  NodeKinds.smartExposure,
  NodeKinds.autofocus,
  NodeKinds.dither,
  NodeKinds.startGuiding,
  NodeKinds.stopGuiding,
  NodeKinds.filterChange,
  NodeKinds.coolCamera,
  NodeKinds.warmCamera,
  NodeKinds.rotator,
  NodeKinds.park,
  NodeKinds.unpark,
  NodeKinds.homeMount,
  NodeKinds.waitTime,
  NodeKinds.delay,
  NodeKinds.notification,
  NodeKinds.script,
  NodeKinds.meridianFlip,
  NodeKinds.openDome,
  NodeKinds.closeDome,
  NodeKinds.parkDome,
  NodeKinds.polarAlignment,
  NodeKinds.openCover,
  NodeKinds.closeCover,
  NodeKinds.calibratorOn,
  NodeKinds.calibratorOff,
  NodeKinds.liveStacking,
  NodeKinds.sciencePhotometry,
  NodeKinds.plugin,
];

String _orNone(Object? value) => value?.toString() ?? '(none)';

String _orDefault(Object? value) => value?.toString() ?? '(default)';

/// A duration in seconds as the sequence stores it ("180.0s"); a sequence
/// diff shows the stored number, not a rounded label.
String _storedSeconds(Object? value) => '${value}s';

/// The node types, one entry each.
abstract final class NodeKinds {
  static final NodeKind<TargetHeaderNode> targetHeader = _targetHeaderKind;
  static final NodeKind<LoopNode> loop = _loopKind;
  static final NodeKind<ParallelNode> parallel = _parallelKind;
  static final NodeKind<ConditionalNode> conditional = _conditionalKind;
  static final NodeKind<RecoveryNode> recovery = _recoveryKind;
  static final NodeKind<InstructionSetNode> instructionSet =
      _instructionSetKind;
  static final NodeKind<TargetSchedulerNode> targetScheduler =
      _targetSchedulerKind;
  static final NodeKind<SlewNode> slew = _slewKind;
  static final NodeKind<CenterNode> center = _centerKind;
  static final NodeKind<ExposureNode> exposure = _exposureKind;
  static final NodeKind<SmartExposureNode> smartExposure = _smartExposureKind;
  static final NodeKind<AutofocusNode> autofocus = _autofocusKind;
  static final NodeKind<DitherNode> dither = _ditherKind;
  static final NodeKind<StartGuidingNode> startGuiding = _startGuidingKind;
  static final NodeKind<StopGuidingNode> stopGuiding = _stopGuidingKind;
  static final NodeKind<FilterChangeNode> filterChange = _filterChangeKind;
  static final NodeKind<CoolCameraNode> coolCamera = _coolCameraKind;
  static final NodeKind<WarmCameraNode> warmCamera = _warmCameraKind;
  static final NodeKind<RotatorNode> rotator = _rotatorKind;
  static final NodeKind<ParkNode> park = _parkKind;
  static final NodeKind<UnparkNode> unpark = _unparkKind;
  static final NodeKind<HomeMountNode> homeMount = _homeMountKind;
  static final NodeKind<WaitTimeNode> waitTime = _waitTimeKind;
  static final NodeKind<DelayNode> delay = _delayKind;
  static final NodeKind<NotificationNode> notification = _notificationKind;
  static final NodeKind<ScriptNode> script = _scriptKind;
  static final NodeKind<MeridianFlipNode> meridianFlip = _meridianFlipKind;
  static final NodeKind<OpenDomeNode> openDome = _openDomeKind;
  static final NodeKind<CloseDomeNode> closeDome = _closeDomeKind;
  static final NodeKind<ParkDomeNode> parkDome = _parkDomeKind;
  static final NodeKind<PolarAlignmentNode> polarAlignment =
      _polarAlignmentKind;
  static final NodeKind<OpenCoverNode> openCover = _openCoverKind;
  static final NodeKind<CloseCoverNode> closeCover = _closeCoverKind;
  static final NodeKind<CalibratorOnNode> calibratorOn = _calibratorOnKind;
  static final NodeKind<CalibratorOffNode> calibratorOff = _calibratorOffKind;
  static final NodeKind<LiveStackingNode> liveStacking = _liveStackingKind;
  static final NodeKind<SciencePhotometryNode> sciencePhotometry =
      _sciencePhotometryKind;
  static final NodeKind<PluginInstructionNode> plugin = _pluginKind;
}
