part of '../device_service.dart';

/// What [DeviceService] reads and writes outside itself beyond the device
/// controllers' ports. The providers layer implements it over the app's
/// state; each member reads that state at the moment it is asked.
abstract interface class DeviceServicePorts implements DeviceControlPorts {
  /// The running build. Throws where the app did not state it (test benches).
  AppVersionInfo get appVersion;

  /// Whether a run is going that could be stopped.
  bool get runCanStop;

  /// What discovery has found, as the drivers listed it.
  List<DeviceInfo> get discoveredDevices;

  /// Applies a camera-settings event to the camera's state.
  void applyCameraSettings(Map<String, dynamic> data);

  /// Applies a device-property event to its device's state.
  void applyDevicePropertyChange(Map<String, dynamic> data);

  /// Applies a device-state event; true when it changed a slot.
  bool applyDeviceStateEvent(bridge.EquipmentEvent event);

  /// The captures the cameras keep changed.
  void noteRetainedCapturesChanged();

  /// Folds a backend sequencer event onto the run's state.
  void applySequencerEvent(SkotiqEvent event);

  ProfileWriter get equipmentProfiles;
  ProfileService get profileService;
  SettingsDao get settingsDao;

  /// The temperature a "Cool to" action cools to.
  set cameraCoolingGoal(double? temp);

  /// The app settings once they have loaded.
  Future<AppSettingsState> get appSettingsLoaded;

  /// Saves [meters] as the site elevation.
  Future<void> adoptSiteElevation(double meters);

  MountSiteReconciler get mountSiteReconciler;
  MountSitePrompt get pendingSiteReconciliation;

  DomeState get dome;
  DomeSink get domeSink;
  WeatherState get weather;
  WeatherSink get weatherSink;
  SafetyMonitorState get safetyMonitor;
  SafetyMonitorSink get safetyMonitorSink;

  DeviceConnectionProgressState get connectProgress;
  DeviceConnectProgressSink get connectProgressSink;

  GuiderState get guider;
  AutofocusingFlag get session;
  AutofocusOverlaySink get autofocusOverlay;
  set autofocusResult(AutofocusResult? result);
  FocuserBacklashCalibrationSettings get focuserBacklashCalibrationSettings;
  FocuserBacklashOfferSink get focuserBacklashOffer;
  GuideStarter get phd2;
  PredictiveAfService get predictiveAf;
  PredictiveAfStatus? get lastPredictiveAfStatus;
  set lastPredictiveAfStatus(PredictiveAfStatus? status);

  /// An autofocus outcome was recorded for the predictive model.
  void noteAutofocusOutcomeRecorded();

  /// Keeps the device layer told of the imaging camera's frame defaults
  /// through [state]; the returned function stops it.
  void Function() followCameraFrameDefaults(StateCameraFrameDefaults state);
}
