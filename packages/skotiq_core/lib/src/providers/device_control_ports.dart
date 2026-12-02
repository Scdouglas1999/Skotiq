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
import '../services/device_service.dart' show DeviceServicePorts;
import '../services/device_service/device_ports.dart';
import '../services/predictive_af_service.dart';
import '../services/profile_service.dart';
import '../services/mount_site/mount_site_reconciler.dart';
import '../database/daos/settings_dao.dart';
import '../models/backend/autofocus_result.dart';
import '../models/backend/device_info.dart';
import '../models/focuser_backlash_calibration.dart';
import '../backend/bridge_events.dart' as ev;
import 'app_version_provider.dart';
import 'autofocus_progress_provider.dart';
import 'database_provider.dart' show settingsDaoProvider;
import 'device_connection_progress_provider.dart';
import 'equipment/camera_frame_defaults_owner.dart';
import 'equipment/device_property_events.dart' as device_events;
import 'equipment/dome_state_provider.dart';
import 'equipment/retained_captures_provider.dart';
import 'equipment/safety_monitor_state_provider.dart';
import 'equipment/weather_state_provider.dart';
import 'focuser_backlash_provider.dart';
import 'guiding_provider.dart' show Phd2Controller, phd2ControllerProvider;
import 'mount_site_provider.dart';
import 'predictive_af_service_providers.dart';
import 'profile_service_provider.dart';
import 'session_provider.dart';
import 'unified_discovery_provider.dart';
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
import 'sequence/sequence_progress.dart'
    show applySequencerEventToSequenceProviders, sequenceExecutionStateProvider;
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
import '../models/app_version_info.dart';
import '../services/device_connection_progress.dart';
import '../models/equipment/camera_frame_defaults.dart';

/// The device controllers' ports over [ref], each read from the app's
/// providers at the moment the controller asks.
DeviceServicePorts deviceControlPortsOf(Ref ref) => _RefDeviceControlPorts(ref);

class _RefDeviceControlPorts implements DeviceServicePorts {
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

  @override
  AppVersionInfo get appVersion => _ref.read(appVersionProvider);

  @override
  bool get runCanStop => _ref.read(sequenceExecutionStateProvider).canStop;

  @override
  List<DeviceInfo> get discoveredDevices =>
      _ref.read(unifiedDiscoveryProvider).rawDevices;

  @override
  void applyCameraSettings(Map<String, dynamic> data) =>
      device_events.applyCameraSettings(_ref.container, data);

  @override
  void applyDevicePropertyChange(Map<String, dynamic> data) =>
      device_events.applyDevicePropertyChange(_ref.container, data);

  @override
  bool applyDeviceStateEvent(ev.EquipmentEvent event) =>
      device_events.applyDeviceStateEvent(_ref.container, event);

  @override
  void noteRetainedCapturesChanged() =>
      _ref.read(retainedCapturesRevisionProvider.notifier).state++;

  @override
  void applySequencerEvent(SkotiqEvent event) =>
      applySequencerEventToSequenceProviders(_ref.read, event);

  @override
  EquipmentProfilesNotifier get equipmentProfiles =>
      _ref.read(equipmentProfilesProvider.notifier);

  @override
  ProfileService get profileService => _ref.read(profileServiceProvider);

  @override
  SettingsDao get settingsDao => _ref.read(settingsDaoProvider);

  @override
  set cameraCoolingGoal(double? temp) =>
      _ref.read(cameraCoolingGoalProvider.notifier).state = temp;

  @override
  Future<AppSettingsState> get appSettingsLoaded =>
      _ref.read(appSettingsProvider.future);

  @override
  Future<void> adoptSiteElevation(double meters) =>
      _ref.read(appSettingsProvider.notifier).updateLocation(elevation: meters);

  @override
  MountSiteReconciler get mountSiteReconciler =>
      _ref.read(mountSiteReconcilerProvider);

  @override
  PendingMountSiteReconciliation get pendingSiteReconciliation =>
      _ref.read(pendingMountSiteReconciliationProvider.notifier);

  @override
  DomeState get dome => _ref.read(domeStateProvider);

  @override
  DomeStateNotifier get domeSink => _ref.read(domeStateProvider.notifier);

  @override
  WeatherState get weather => _ref.read(weatherStateProvider);

  @override
  WeatherStateNotifier get weatherSink =>
      _ref.read(weatherStateProvider.notifier);

  @override
  SafetyMonitorState get safetyMonitor => _ref.read(safetyMonitorStateProvider);

  @override
  SafetyMonitorStateNotifier get safetyMonitorSink =>
      _ref.read(safetyMonitorStateProvider.notifier);

  @override
  DeviceConnectionProgressState get connectProgress =>
      _ref.read(deviceConnectionProgressProvider);

  @override
  DeviceConnectionProgressNotifier get connectProgressSink =>
      _ref.read(deviceConnectionProgressProvider.notifier);

  @override
  GuiderState get guider => _ref.read(guiderStateProvider);

  @override
  SessionStateNotifier get session => _ref.read(sessionStateProvider.notifier);

  @override
  AutofocusOverlayNotifier get autofocusOverlay =>
      _ref.read(autofocusOverlayProvider.notifier);

  @override
  set autofocusResult(AutofocusResult? result) =>
      _ref.read(autofocusResultProvider.notifier).state = result;

  @override
  FocuserBacklashCalibrationSettings get focuserBacklashCalibrationSettings =>
      _ref.read(focuserBacklashCalibrationSettingsProvider);

  @override
  FocuserBacklashOfferNotifier get focuserBacklashOffer =>
      _ref.read(focuserBacklashOfferSessionProvider.notifier);

  @override
  Phd2Controller get phd2 => _ref.read(phd2ControllerProvider);

  @override
  PredictiveAfService get predictiveAf =>
      _ref.read(predictiveAfServiceProvider);

  @override
  PredictiveAfStatus? get lastPredictiveAfStatus =>
      _ref.read(lastPredictiveAfStatusProvider);

  @override
  set lastPredictiveAfStatus(PredictiveAfStatus? status) =>
      _ref.read(lastPredictiveAfStatusProvider.notifier).state = status;

  @override
  void noteAutofocusOutcomeRecorded() =>
      _ref.read(autofocusOutcomesRecordedProvider.notifier).state++;

  @override
  void Function() followCameraFrameDefaults(StateCameraFrameDefaults state) =>
      CameraFrameDefaultsOwner(ref: _ref, state: state).dispose;
}
