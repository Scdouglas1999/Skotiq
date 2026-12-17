import 'dart:convert';
import 'dart:async';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import '../errors/bridge_error_message.dart' show skotiqErrorOfReport;
import '../errors/error_text.dart';
import 'device_service/connect_attempts.dart';
import '../models/equipment_profile_model.dart';
import '../database/daos/settings_dao.dart' show SettingsDao;
import '../settings/app_settings_state.g.dart' show AppSettingsState;
import '../models/app_screen.dart';
import '../models/app_version_info.dart';
import '../models/backend/device_slot_kinds.dart';
import '../models/equipment/camera_frame_defaults.dart';
import '../models/equipment/profile_guide_camera.dart';
import 'device_connection_progress.dart';
import '../backend/bridge_event_codec.dart';
import '../backend/remote_host.dart';
import '../backend/skotiq_backend.dart';
import '../errors/device_connect_exception.dart';
import '../errors/skotiq_exception.dart' show ConnectionException;
import '../errors/skotiq_error.dart' show saysCanceled;
import '../models/equipment/equipment_models.dart';
import '../models/imaging/autofocus_request.dart';
import '../models/operation_type.dart';
import '../models/imaging/imaging_models.dart' show AutofocusSettings;
import '../utils/device_id.dart';
import 'camera_temperature_poller.dart';
import 'camera_warmup_controller.dart';
import 'device_heartbeat_router.dart';
import 'device_reconnect_coordinator.dart';
import 'device_exceptions.dart';
import 'mount_home_watcher.dart';
import 'mount_slew_watcher.dart';
import 'notification/event_classifier.dart' show ConnectingDevices;
import 'notification/notification_router.dart' show NotificationRouter;
import 'phd2_launcher.dart';
import '../backend/phd2_status_poll.dart';
import 'predictive_af_service.dart';
import 'switch_channel_service.dart';
import 'device_service_lifecycle.dart';
import 'device_service/profile_device_resolution.dart';
import 'device_service/device_ports.dart';
import 'device_service/mount_controller.dart';
import 'device_service/rotator_controller.dart';
import 'device_service/focuser_controller.dart';
import 'device_service/filter_wheel_controller.dart';
import '../models/focuser_backlash_calibration.dart';
import '../models/mount_site_reconciliation.dart';
import '../models/rig_activity.dart';
import '../models/backend/backend_types.dart';
import '../utils/logging_service.dart' show LogLevel;
import 'mount_site/mount_site_reconciler.dart';
import 'profile_service.dart';
import '../models/notification/notification_categories.dart'
    show NotificationCategory;

part 'device_service/service_ports.dart';
part 'device_service/event_handling.dart';
part 'device_service/control_helpers.dart';
part 'device_service/connections/device_connections.dart';
part 'device_service/connections/imaging_chain.dart';
part 'device_service/connections/guider_and_rotator.dart';
part 'device_service/connections/environment.dart';
part 'device_service/connections/environment_codes.dart';
part 'device_service/connections/switch_device.dart';
part 'device_service/device_slots.dart';
part 'device_service/profile_connections.dart';
part 'device_service/autofocus_controls.dart';
part 'device_service/focuser_backlash_calibration.dart';
part 'device_service/guiding_sequencer_controls.dart';

/// Sends the operator's manual [command] through [send] when the run admits
/// it, holding a paused run on [holdsRunOn] (the run's own host) meanwhile;
/// throws the run's refusal otherwise.
typedef ManualCommandSender =
    Future<void> Function(
      RigActivity command,
      Future<void> Function() send, {
      SequencerBackend? holdsRunOn,
    });

/// Service for managing device discovery and connections
///
/// This service uses the SkotiqBackend abstraction to communicate
/// with devices via different backends (FFI for desktop, Network for mobile).
class DeviceService {
  final SkotiqBackend _backend;

  StreamSubscription? _eventSubscription;
  late final CameraTemperaturePoller _temperaturePoller;

  /// Stops following the imaging camera's frame defaults; null when this
  /// backend is not told them.
  void Function()? _stopFrameDefaults;
  late final CameraWarmupController _warmupController;

  /// On a remote client, follows the host's warm-up until it ends.
  Timer? _hostWarmUpWatch;

  late final Phd2Launcher _phd2Launcher;
  late final DeviceReconnectCoordinator _reconnectCoordinator;

  /// Where each of this service's own connects stands; consulted before a
  /// native connection event writes a slot.
  final ConnectAttempts _attempts;

  /// Follows every device's connects, so the `Error` of a connect that did
  /// not succeed is told here and a lost device by the notification router,
  /// which follows them the same way.
  final ConnectingDevices _connecting = ConnectingDevices();

  /// When each `deviceId::message` failed connect was last told, for
  /// [_deviceErrorToastWindow]. It belongs to this backend: a swap clears it.
  final Map<String, DateTime> _recentDeviceErrorToasts = <String, DateTime>{};
  late final DeviceHeartbeatRouter _heartbeat;
  late final SwitchChannelService _switchChannels;

  final MountController mount;
  final RotatorController rotator;
  late final FocuserController focuser;
  late final FilterWheelController filterWheel;

  /// Bound on the discovery that checks a profile's positional device ids
  /// before Connect All. ASCOM enumeration is the slow part.
  static const Duration _profilePositionDiscoveryTimeout = Duration(
    seconds: 20,
  );

  /// The device each profile slot resolved to, and the model it must be,
  /// keyed by slot label (`camera`, `guide camera`, ...). Read by
  /// [_expectedModelFor] before the profile itself, which may not have
  /// caught up with a correction written a moment earlier.
  final Map<String, ({String deviceId, String model})> _slotExpectations = {};

  /// The profile [_slotExpectations] were resolved for.
  int? _slotExpectationsProfileId;

  /// [_slotExpectations] for [label], while the active profile is still the
  /// one they were resolved for.
  ({String deviceId, String model})? _slotExpectation(String label) {
    final profileId = _ports.activeProfile?.id;
    if (profileId == null || profileId != _slotExpectationsProfileId) {
      return null;
    }
    return _slotExpectations[label];
  }

  Timer? _environmentPollTimer;
  bool _environmentPollInFlight = false;
  int _safetyMonitorFailedReads = 0;

  /// Failed safety reads in a row after which the monitor counts as dropped
  /// and is handed to the reconnect coordinator. Its native heartbeat never
  /// reports a drop (`HeartbeatConfig::for_safety_monitor`), so this poll is
  /// the only place a lost monitor shows.
  static const int _safetyMonitorDropReads = 3;

  /// How often environmental / dome telemetry is re-read while a relevant device
  /// is connected.
  ///
  /// Public so a UI showing the AGE of these readings can assert its own ticker
  /// runs faster than this; ticking at the same period samples a fixed phase
  /// offset between two timers rather than elapsed time.
  static const Duration environmentPollInterval = Duration(seconds: 5);

  /// Hard cap on a single environmental / dome telemetry read.
  ///
  /// Without it a driver that accepts the call and never answers pins
  /// `_environmentPollInFlight` for the rest of the process: every later tick
  /// returns early, `setError` is never reached, and the card keeps rendering
  /// the last good value — a safety monitor frozen on "SAFE" while nothing is
  /// being read. Shorter than the 5 s tick so a wedged read surfaces
  /// as an error before the next poll instead of silently stacking up.
  static const Duration _environmentReadTimeout = Duration(seconds: 4);

  /// In-flight guarded operations — backend swap waits for zero.
  int _inFlightOperations = 0;
  final List<Completer<void>> _quiesceWaiters = [];

  bool _disposed = false;

  /// Connects under way, by slot and device id. A second connect of the same
  /// device while one is under way waits for that one: two opens of one
  /// driver race each other (both register it, open it, start a heartbeat,
  /// and launch PHD2 twice), and a connect-all pressed while the start-up
  /// sweep waits on discovery would otherwise do just that.
  final Map<(DeviceType, String), Future<void>> _connectsUnderWay = {};

  static const Duration _quiesceTimeout = Duration(seconds: 30);

  /// Guard against concurrent autofocus runs. Only one AF can run at a time
  /// since the focuser and camera are shared hardware resources.
  bool _isAutofocusRunning = false;
  bool _autofocusCancelRequested = false;

  bool get isAutofocusRunning => _isAutofocusRunning;

  /// Guard against a backlash calibration overlapping an autofocus sweep or
  /// another calibration: both drive the same camera and focuser.
  bool _isFocuserBacklashCalibrationRunning = false;

  bool get isFocuserBacklashCalibrationRunning =>
      _isFocuserBacklashCalibrationRunning;

  /// The build stamped into a calibration record, so a stored figure can be
  /// traced to the version that measured it.
  ///
  /// [appVersionProvider] throws when it has not been overridden, which is
  /// every test bench. An unstamped record is honest; a made-up version is
  /// not, so the fallback is blank rather than a plausible number.
  String _appVersionForCalibrationRecord() {
    try {
      return _ports.appVersion.toString();
    } catch (_) {
      return '';
    }
  }

  /// The linked host's devices, or null where the devices are this
  /// process's own.
  final HostDeviceControl? _hostDevices;

  /// True on a companion: the imaging host owns every device, so this client
  /// never tears one down to clean up after its own failed request.
  bool get _hostOwnsDevices => _hostDevices != null;

  /// The notification router every operator notice this service raises goes
  /// through; null tells nothing.
  final NotificationRouter Function()? _notices;

  /// Tell the operator through the notification router, on [category]'s row.
  ///
  /// [runStep] marks a happening a run also makes as its own step, which the
  /// run's screens show: it is not told while a run is going.
  void _tell(
    NotificationCategory category, {
    required String title,
    required String body,
    EventSeverity severity = EventSeverity.info,
    Set<AppScreen> quietOn = const {},
    bool runStep = false,
  }) {
    if (runStep && _ports.runCanStop) return;
    _notices?.call().routeRendered(
      category: category,
      title: title,
      body: body,
      severity: severity,
      quietOn: quietOn,
    );
  }

  /// [attempts] is shared with whatever else writes device slots (see
  /// `connectAttemptsProvider`). [hostDevices] and [hostLink] are the linked
  /// host's, or null where the devices are this process's own.
  /// [autofocusSucceeded] hears of every autofocus sweep that succeeded
  /// outside a plan's own steps (see [noteManualAutofocusSucceeded]).
  DeviceService(
    this._backend, {
    required DeviceServicePorts ports,
    ConnectAttempts? attempts,
    HostDeviceControl? hostDevices,
    HostLink? hostLink,
    required ManualCommandSender manualCommand,
    NotificationRouter Function()? notices,
    void Function()? autofocusSucceeded,
  }) : _attempts = attempts ?? ConnectAttempts(),
       _ports = ports,
       _sendManualCommand = manualCommand,
       _hostDevices = hostDevices,
       _notices = notices,
       _autofocusSucceeded = autofocusSucceeded,
       mount = MountController(backend: _backend, ports: ports),
       rotator = RotatorController(backend: _backend, ports: ports) {
    _temperaturePoller = CameraTemperaturePoller(
      ports: ports,
      backend: _backend,
      hostLink: hostLink,
    );
    _warmupController = CameraWarmupController(ports: ports, backend: _backend);
    // A linked client's host states the frame defaults there.
    if (_backend case final CameraFrameDefaultsBackend camera) {
      _stopFrameDefaults = ports.followCameraFrameDefaults(
        (deviceId, defaults) => camera.stateCameraFrameDefaults(
          deviceId,
          gain: defaults.gain,
          offset: defaults.offset,
          readoutMode: defaults.readoutMode,
        ),
      );
    }
    _phd2Launcher = Phd2Launcher(notices: notices);
    _heartbeat = DeviceHeartbeatRouter(ports: ports);
    _reconnectCoordinator = DeviceReconnectCoordinator(
      log: ports.log,
      backend: _backend,
      hostOwnsRecovery: hostDevices != null,
      surfaceReconnecting: (deviceId) =>
          _heartbeat.surfaceReconnecting(deviceId: deviceId),
      notices: notices,
    );
    _switchChannels = SwitchChannelService(
      ports: ports,
      backend: _backend,
      hostDevices: hostDevices,
      notices: notices,
    );
    focuser = FocuserController(
      backend: _backend,
      ports: ports,
      isAutofocusRunning: () => _isAutofocusRunning,
      tell: _tell,
    );
    filterWheel = FilterWheelController(
      backend: _backend,
      ports: ports,
      focuser: focuser,
      isAutofocusRunning: () => _isAutofocusRunning,
    );
    DeviceServiceLifecycle.register(this);
    _initEventListening();
  }

  /// Active equipment profile from [equipmentProfilesProvider] (host API or local DB).
  EquipmentProfileModel? get _activeProfile => _ports.activeProfile;

  void _initEventListening() {
    _eventSubscription?.cancel();
    _eventSubscription = _backend.eventStream.listen(
      (event) {
        if (event.category == EventCategory.equipment) {
          _handleEquipmentEvent(event);
        } else if (event.category == EventCategory.sequencer) {
          _handleSequencerEvent(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _ports.log(
          (logger) => logger.error(
            'DeviceService equipment event stream error: $error',
            source: 'DeviceService',
          ),
        );
        if (!_disposed) {
          _initEventListening();
        }
      },
      cancelOnError: false,
    );
  }

  /// Wait until all guarded in-flight operations complete.
  Future<void> quiesce({Duration? timeout}) async {
    if (_inFlightOperations == 0) {
      return;
    }
    final completer = Completer<void>();
    _quiesceWaiters.add(completer);
    await completer.future.timeout(
      timeout ?? _quiesceTimeout,
      onTimeout: () {
        throw TimeoutException(
          'Device operations did not complete within '
          '${(timeout ?? _quiesceTimeout).inSeconds}s',
        );
      },
    );
  }

  /// Stop reading Disconnected events as lost devices and quiesce before a
  /// backend swap disposes this service instance.
  Future<void> prepareForBackendSwap() async {
    _reconnectCoordinator.prepareForBackendSwap();
    cancelWarmCamera(restorePriorSetting: false);
    _temperaturePoller.stop();
    _environmentPollTimer?.cancel();
    _environmentPollTimer = null;
    if (_isAutofocusRunning) {
      await _cancelAutofocus();
    }
    if (_isFocuserBacklashCalibrationRunning) {
      await _cancelFocuserBacklashCalibration();
    }
    focuser.cancelVerify();
    rotator.cancelVerify();
    mount.releaseSlewWatch();
    filterWheel.cancelVerify();
    focuser.clearWheelOffsets();
    _recentDeviceErrorToasts.clear();
    await quiesce();
  }

  Future<T> _trackInFlight<T>(Future<T> Function() operation) async {
    _inFlightOperations++;
    try {
      return await operation();
    } finally {
      _inFlightOperations--;
      if (_inFlightOperations == 0) {
        final waiters = List<Completer<void>>.from(_quiesceWaiters);
        _quiesceWaiters.clear();
        for (final waiter in waiters) {
          if (!waiter.isCompleted) {
            waiter.complete();
          }
        }
      }
    }
  }

  void dispose() {
    _disposed = true;
    mount.dispose();
    rotator.dispose();
    focuser.dispose();
    filterWheel.dispose();
    DeviceServiceLifecycle.unregister(this);
    _eventSubscription?.cancel();
    _environmentPollTimer?.cancel();
    _environmentPollTimer = null;
    _temperaturePoller.dispose();
    _warmupController.dispose();
    _stopFrameDefaults?.call();
    _hostWarmUpWatch?.cancel();
    _hostWarmUpWatch = null;
  }

  /// Discover available devices of a specific type
  ///
  /// Returns a list of [DeviceInfo] objects representing available devices.
  Future<List<DeviceInfo>> discoverDevices(DeviceType type) async {
    return await _backend.discoverDevices(type);
  }

  /// Discover INDI devices at a specific server address
  Future<List<DeviceInfo>> discoverIndiAtAddress(String host, int port) async {
    // Backend returns DeviceInfo directly
    return await _backend.discoverIndiAtAddress(host, port);
  }

  /// Discover Alpaca devices at a specific server address
  Future<List<DeviceInfo>> discoverAlpacaAtAddress(
    String host,
    int port,
  ) async {
    // Backend returns DeviceInfo directly
    return await _backend.discoverAlpacaAtAddress(host, port);
  }

  /// Connect [deviceId] into [type]'s slot, first releasing whatever device
  /// holds it. Throws when the device does not come up.
  ///
  /// [host] / [port] apply to a PHD2 guider only: they pin the endpoint for
  /// this connect instead of the configured PHD2 host and port.
  Future<void> connect(
    DeviceType type,
    String deviceId, {
    String? host,
    int? port,
  }) {
    // A PHD2 connect pinned to an endpoint is its own request.
    if (host != null || port != null) {
      return _connect(type, deviceId, host: host, port: port);
    }
    final key = (type, deviceId);
    final underWay = _connectsUnderWay[key];
    if (underWay != null) return underWay;
    final attempt = _connect(type, deviceId);
    _connectsUnderWay[key] = attempt;
    void settle() {
      if (identical(_connectsUnderWay[key], attempt)) {
        _connectsUnderWay.remove(key);
      }
    }

    attempt.then((_) => settle(), onError: (Object _) => settle());
    return attempt;
  }

  /// Start PHD2 when it is configured on this machine and its port is
  /// closed (see `Phd2Launcher.ensureRunning`); nothing for a PHD2 on
  /// another machine or one the imaging host runs. Throws when PHD2 cannot
  /// be started. Connecting to it is the native layer's: it reconnects to a
  /// PHD2 whose connection dropped on its own.
  Future<void> ensurePhd2Running() => _ensurePhd2Running();

  /// Disconnect the device in [type]'s slot. Throws
  /// [DeviceNotConnectedException] when the slot is empty.
  Future<void> disconnect(DeviceType type) => _disconnect(type);

  Future<CameraRecommendedSettings> queryRecommendedCameraSettings(
    String deviceId,
  ) => _queryRecommendedCameraSettings(deviceId);
  Future<void> setCameraCooling({required bool enabled, double? targetTemp}) =>
      _setCameraCooling(enabled: enabled, targetTemp: targetTemp);

  /// Cool the camera to [target] °C, the operator's "cool to" on every
  /// screen. A warm-up in progress gives way, a target past the setpoint
  /// range the cooler reports is sent as the nearest end of it, and the
  /// cooling settings and camera state record the setpoint. Returns the
  /// setpoint sent.
  Future<double> coolCamera(double target) => _coolCamera(target);

  /// Turn the cooler off at once; a warm-up in progress stops first, so its
  /// next step does not turn the cooler back on.
  Future<void> coolerOff() => _coolerOff();
  Future<CameraWarmupOutcome> warmCamera({double ratePerMin = 2.0}) =>
      _warmCamera(ratePerMin: ratePerMin);

  /// See [CameraWarmupController.cancel]. Pass `restorePriorSetting: false`
  /// when a cooler command of your own follows immediately.
  void cancelWarmCamera({bool restorePriorSetting = true}) =>
      _cancelWarmCamera(restorePriorSetting: restorePriorSetting);

  /// Connect the camera the built-in guider takes its frames with. It is a
  /// second camera: it never takes the imaging camera's place, so the
  /// imaging camera stays connected and selected.
  Future<void> connectGuideCamera(String deviceId) =>
      _connectGuideCamera(deviceId);

  /// Connect a profile's device guider, connecting its guide camera first
  /// when it has one (the built-in guider takes its frames there).
  Future<void> connectDeviceGuider(
    String guiderId, {
    String? guideCameraId,
  }) async {
    if (guideCameraId != null && guideCameraId.isNotEmpty) {
      await _connectGuideCamera(guideCameraId);
    }
    await _connect(DeviceType.guider, guiderId);
  }

  /// Whether [deviceId]'s most recent disconnect was user-initiated (within
  /// the coordinator's debounce window). Exposed so external watchers —
  /// e.g. the PHD2 controller's crash-relaunch path — can distinguish a
  /// deliberate disconnect from a process/link loss.
  bool isUserInitiatedDisconnect(String deviceId) =>
      _reconnectCoordinator.isUserInitiatedDisconnect(deviceId);

  /// Record a user-initiated disconnect for [deviceId] and cancel any pending
  /// auto-reconnect for it. Exposed so a controller that tears a device down
  /// through its own path (the PHD2 controller's `disconnect()`) can mark the
  /// intent SYNCHRONOUSLY — before the Disconnected event races back — so the
  /// crash-relaunch path treats it as deliberate rather than a link loss.
  void markUserInitiatedDisconnect(String deviceId) =>
      _markUserInitiatedDisconnect(deviceId);

  /// Re-read dome telemetry now and publish it to `domeStateProvider`.
  ///
  /// Called right after a dome command so the card's shutter / park / azimuth
  /// readouts reflect the command instead of holding the pre-command reading
  /// for up to one 5 s poll interval. Best-effort by design.
  Future<void> refreshDomeStatus() => _refreshDomeStatus();
  Future<void> refreshSwitchChannels() => _refreshSwitchChannels();
  Future<void> setSwitchChannel(int channelIndex, bool on) =>
      _setSwitchChannel(channelIndex, on);
  Future<void> setSwitchChannelValue(int channelIndex, double value) =>
      _setSwitchChannelValue(channelIndex, value);

  Stream<DeviceConnectProgress> connectAllFromProfile(
    EquipmentProfileModel profile,
  ) => _connectAllFromProfile(profile);

  /// Connect every device [profile] assigns, each on its own, and report the
  /// sweep through [deviceConnectionProgressProvider]. [source] names what
  /// started it ("Connect All", "Startup auto-connect").
  Future<ConnectSweepResult> connectProfile(
    EquipmentProfileModel profile, {
    String source = 'Connect All',
  }) => _connectProfile(profile, source: source);

  /// Try again the devices that failed in the last sweep.
  Future<ConnectSweepResult> retryFailedConnects() => _retryFailedConnects();

  /// Try [type]'s device again after it failed: the device its slot holds,
  /// or the one that last failed to connect there. Throws the failure; the
  /// slot shows it too.
  Future<void> retryConnect(DeviceType type) => _retryConnect(type);

  Future<DisconnectAllResult> disconnectAll() => _disconnectAll();

  /// Why a slew command fails when the backend is swapped while it waits.
  static const String slewWatchReleasedMessage =
      MountController.slewWatchReleasedMessage;

  /// Slew to J2000 [ra] hours / [dec] degrees and complete once the mount
  /// has arrived (see [MountSlewWatcher]); throws [MountSlewException] when
  /// it does not get there. The host stops the guider first
  /// ([GuiderForMove]): with the guider not answering this throws
  /// [GuiderNotAnsweringException] and the mount stays where it is, unless
  /// the operator chose to move anyway ([guiderSilentOk], or the standing
  /// answer in [guiderSilentMoveAcceptedProvider]).
  Future<void> slewMountToCoordinates(
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  }) => _manualCommand(
    RigActivity.slew,
    () => mount.slewToCoordinates(ra, dec, guiderSilentOk: guiderSilentOk),
  );
  Future<void> syncMountToCoordinates(double ra, double dec) =>
      _trackInFlight(() => mount.syncToCoordinates(ra, dec));
  Future<void> parkMount() => _trackInFlight(mount.park);
  Future<void> unparkMount() => _trackInFlight(mount.unpark);
  Future<void> setMountTracking(bool enabled) =>
      _trackInFlight(() => mount.setTracking(enabled));
  Future<void> setMountTrackingRate(int rate) =>
      _trackInFlight(() => mount.setTrackingRate(rate));
  Future<void> abortMountSlew() => _trackInFlight(mount.abortSlew);
  Future<MountHomeOutcome> findMountHome() => _trackInFlight(mount.findHome);
  Future<void> setMountParkHere() => _trackInFlight(mount.setParkHere);
  Future<void> pulseGuidMount({
    required String direction,
    required int durationMs,
  }) => _trackInFlight(
    () => mount.pulseGuide(direction: direction, durationMs: durationMs),
  );

  Future<void> moveFocuserTo(int position) =>
      _manualCommand(RigActivity.focuserMove, () => focuser.moveTo(position));
  Future<void> moveFocuserRelative(int delta) => _manualCommand(
    RigActivity.focuserMove,
    () => focuser.moveRelative(delta),
  );
  Future<void> haltFocuser() => _trackInFlight(focuser.halt);
  Future<void> moveRotatorTo(double angle) =>
      _manualCommand(RigActivity.rotatorMove, () => rotator.moveTo(angle));
  Future<void> moveRotatorRelative(double delta) => _manualCommand(
    RigActivity.rotatorMove,
    () => rotator.moveRelative(delta),
  );
  Future<void> haltRotator() => _trackInFlight(rotator.halt);
  Future<void> setRotatorReversed(bool reversed) =>
      _trackInFlight(() => rotator.setReversed(reversed));
  Future<void> syncRotatorToPa(double positionAngle) =>
      _trackInFlight(() => rotator.syncToPa(positionAngle));

  /// Run autofocus with the saved autofocus settings, the active filter's
  /// own values first. Refused until the settings have loaded.
  Future<AutofocusResult> runAutofocus() => _trackInFlight(_runAutofocus);
  Future<void> cancelAutofocus() => _trackInFlight(_cancelAutofocus);

  final void Function()? _autofocusSucceeded;

  /// An autofocus sweep this process ran outside a plan's own steps succeeded:
  /// one an operator started here, or one the imaging host ran for a linked
  /// client.
  void noteManualAutofocusSucceeded() => _autofocusSucceeded?.call();

  /// Consult the focus model before an autofocus sweep the imaging host runs
  /// for a companion, and return the callback that trains the model on the
  /// converged result. The host owns the model, so a sweep a companion asks
  /// for trains it exactly like a local one.
  Future<Future<void> Function(AutofocusResult result)>
  predictiveAfRecorderForSweep({required String method}) async {
    final context = await _consultPredictiveAf(method: method);
    return (result) =>
        _recordPredictiveAfOutcome(context: context, result: result);
  }

  /// Measure the connected focuser's backlash. A refusal comes back in the
  /// result; an exception means the run could not happen at all.
  Future<FocuserBacklashResult> calibrateFocuserBacklash({
    int? centerPosition,
  }) => _trackInFlight(
    () => _calibrateFocuserBacklash(centerPosition: centerPosition),
  );

  Future<void> cancelFocuserBacklashCalibration() =>
      _trackInFlight(_cancelFocuserBacklashCalibration);

  /// What a calibration run would cost, before agreeing to it.
  Future<FocuserBacklashCalibrationPlan> planFocuserBacklashCalibration({
    int? centerPosition,
  }) => _trackInFlight(
    () => _planFocuserBacklashCalibration(centerPosition: centerPosition),
  );
  Future<void> setFilterWheelPosition(int position) => _manualCommand(
    RigActivity.filterChange,
    () => filterWheel.setPosition(position),
  );
  Future<void> setFilterWheelNames(List<String> names) =>
      _trackInFlight(() => filterWheel.setNames(names));

  Future<void> stopGuiding() => _stopGuiding();

  final ManualCommandSender _sendManualCommand;
  final DeviceServicePorts _ports;

  /// Runs [send], a manual [command] that lasts as long as [send] does (a
  /// held jog), as every hand command here runs: refused while the run
  /// drives the rig, and a paused run held until [send] completes.
  Future<void> runManualCommand(
    RigActivity command,
    Future<void> Function() send,
  ) => _manualCommand(command, send);

  /// A manual [command], sent only when the run admits it. A linked host
  /// admits it again and holds its own paused run.
  Future<void> _manualCommand(
    RigActivity command,
    Future<void> Function() send,
  ) => _trackInFlight(
    () => _sendManualCommand(
      command,
      send,
      holdsRunOn: _hostOwnsDevices ? null : _backend,
    ),
  );

  /// Ask the running sequence to flip at its next safe point. See
  /// [SequencerBackend.sequencerRequestMeridianFlip]; throws with the reason
  /// when the flip cannot run now.
  Future<void> requestSequenceMeridianFlip() => _requestSequenceMeridianFlip();
}
