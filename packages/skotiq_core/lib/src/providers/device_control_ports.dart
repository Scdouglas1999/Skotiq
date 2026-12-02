import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/skotiq_backend.dart';
import '../models/backend/backend_types.dart';
import '../models/equipment/equipment_models.dart';
import '../models/equipment_profile_model.dart';
import '../models/imaging/imaging_models.dart'
    show CoolingSettings, CoolingStatus;
import '../models/sequence/sequence_models.dart'
    show SequenceExecutionStateCapabilities;
import '../models/operation_type.dart';
import '../services/device_service/device_ports.dart';
import '../services/mount_home_watcher.dart';
import '../services/mount_slew_watcher.dart';
import '../settings/app_settings_state.g.dart' show AppSettingsState;
import '../utils/logging_service.dart';
import 'equipment/device_slots.dart';
import 'equipment/guider_silent_move.dart';
import 'equipment/guider_state_provider.dart';
import 'equipment/mount_state_provider.dart';
import 'equipment/rotator_state_provider.dart';
import 'equipment/switch_state_provider.dart';
import 'async_scope.dart';
import 'equipment/camera_state_provider.dart';
import 'equipment/device_read_health_provider.dart';
import 'capability_provider.dart' show cameraCapabilitiesProvider;
import 'imaging_provider.dart'
    show
        coolingSettingsProvider,
        coolingStatusProvider,
        temperatureHistoryProvider;
import 'sequence/sequence_progress.dart' show sequenceExecutionStateProvider;
import 'device_heartbeat_health_provider.dart';
import 'equipment/filter_wheel_state_provider.dart';
import 'equipment/focuser_state_provider.dart';
import 'equipment/focuser_temp_compensation_provider.dart';
import 'filter_offset_provider.dart';
import 'profiles_provider.dart';
import 'settings_provider.dart';
import 'logging_service_provider.dart';
import 'mount_home_watcher_provider.dart';
import 'mount_slew_watcher_providers.dart';
import 'operation_progress_provider.dart';
import 'ui_notification_provider.dart';

/// The device controllers' ports over [ref], each read from the app's
/// providers at the moment the controller asks.
DeviceControlPorts deviceControlPortsOf(Ref ref) => _RefDeviceControlPorts(ref);

class _RefDeviceControlPorts implements DeviceControlPorts {
  _RefDeviceControlPorts(this._ref);

  final Ref _ref;

  @override
  void log(void Function(LoggingService logger) emit) => logSafely(_ref, emit);

  @override
  LoggingService get logger => _ref.read(loggingServiceProvider);

  @override
  DeviceSlotState<Object?> slot(DeviceType type) =>
      readDeviceSlot(_ref.container, type);

  @override
  OperationsSink get operations => _ref.read(activeOperationsProvider.notifier);

  @override
  MountState get mount => _ref.read(mountStateProvider);

  @override
  MountStateSink get mountSink => _ref.read(mountStateProvider.notifier);

  @override
  void Function(MountSlewProgress? progress) get slewProgress {
    final controller = _ref.read(mountSlewProgressProvider.notifier);
    return (progress) => controller.state = progress;
  }

  @override
  bool get guiderSilentMoveAccepted =>
      _ref.read(guiderSilentMoveAcceptedProvider);

  @override
  set guiderSilentMoveAccepted(bool accepted) =>
      _ref.read(guiderSilentMoveAcceptedProvider.notifier).state = accepted;

  @override
  void warnOperator({required String title, required String message}) => _ref
      .read(uiNotificationProvider.notifier)
      .show(title: title, message: message, level: UiNotificationLevel.warning);

  @override
  MountSlewWatcherFactory get slewWatchers =>
      _ref.read(mountSlewWatcherFactoryProvider);

  @override
  MountHomeWatcherFactory get homeWatchers =>
      _ref.read(mountHomeWatcherFactoryProvider);

  @override
  RotatorState get rotator => _ref.read(rotatorStateProvider);

  @override
  RotatorStateSink get rotatorSink => _ref.read(rotatorStateProvider.notifier);

  @override
  FocuserState get focuser => _ref.read(focuserStateProvider);

  @override
  FocuserStateSink get focuserSink => _ref.read(focuserStateProvider.notifier);

  @override
  FilterWheelState get filterWheel => _ref.read(filterWheelStateProvider);

  @override
  FilterWheelStateSink get filterWheelSink =>
      _ref.read(filterWheelStateProvider.notifier);

  @override
  AppSettingsState? get appSettings =>
      _ref.read(appSettingsProvider).valueOrNull;

  @override
  ({Map<String, int> offsets}) get filterOffsets =>
      (offsets: _ref.read(filterOffsetProvider).offsets);

  @override
  OffsetMoveListener get offsetMoves =>
      _ref.read(idleFocusCompensationProvider);

  @override
  EquipmentProfileModel? get activeProfile =>
      _ref.read(activeEquipmentProfileProvider);

  @override
  List<String>? get sessionFilterNames => _ref.read(sessionFilterNamesProvider);

  @override
  HeartbeatHealthSink get heartbeatHealth =>
      _ref.read(deviceHeartbeatHealthProvider.notifier);

  @override
  CameraStateSnapshot get camera => _ref.read(cameraStateProvider);

  @override
  CameraStateSink get cameraSink => _ref.read(cameraStateProvider.notifier);

  @override
  bool get runCanStart => _ref.read(sequenceExecutionStateProvider).canStart;

  @override
  DeviceReadHealthSink get readHealth =>
      _ref.read(deviceReadHealthProvider.notifier);

  @override
  TemperatureHistorySink get temperatureHistory =>
      _ref.read(temperatureHistoryProvider.notifier);

  @override
  set coolingStatus(CoolingStatus status) =>
      _ref.read(coolingStatusProvider.notifier).state = status;

  @override
  double? coolerMaxTempC(String deviceId) => _ref
      .read(cameraCapabilitiesProvider(deviceId))
      .valueOrNull
      ?.coolerMaxTempC;

  @override
  bool get runOwnsHardware =>
      _ref.read(sequenceExecutionStateProvider).ownsHardware;

  @override
  CoolingSettings get coolingSettings => _ref.read(coolingSettingsProvider);

  @override
  set coolingSettings(CoolingSettings settings) =>
      _ref.read(coolingSettingsProvider.notifier).state = settings;

  @override
  SwitchState get switchState => _ref.read(switchStateProvider);

  @override
  SwitchStateSink get switchSink => _ref.read(switchStateProvider.notifier);

  @override
  GuiderStateSink get guiderSink => _ref.read(guiderStateProvider.notifier);

  @override
  DeviceConnectionNotifier connection(DeviceType type) =>
      readDeviceConnectionNotifier(_ref.container, type);

  @override
  bool isCurrentBackend(SkotiqBackend backend) =>
      _ref.backendScopeOver(backend).isCurrent;
}
