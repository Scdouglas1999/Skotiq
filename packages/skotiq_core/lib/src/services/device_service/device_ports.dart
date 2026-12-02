import 'package:skotiq_bridge/skotiq_bridge.dart' show HeartbeatStatus;

import '../../backend/skotiq_backend.dart';
import '../../models/backend/autofocus_result.dart';
import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/equipment_profile_model.dart';
import '../../models/imaging/imaging_models.dart'
    show CoolingSettings, CoolingStatus;
import '../../models/notification/notification_categories.dart'
    show NotificationCategory;
import '../../models/mount_site_reconciliation.dart';
import '../../models/operation_type.dart';
import '../../settings/app_settings_state.g.dart' show AppSettingsState;
import '../../utils/logging_service.dart';
import '../device_exceptions.dart' show DeviceConnectProgress;
import '../mount_home_watcher.dart';
import '../mount_slew_watcher.dart';

/// The connection surface of a device slot, as the device table
/// (`equipment/device_slots.dart`) hands it out.
///
/// An interface separate from `DeviceSlotNotifier` because widget suites
/// replace a slot's notifier with a fake that `implements` it.
abstract interface class DeviceConnectionNotifier {
  DeviceConnectionState get connectionState;
  String? get deviceId;

  Future<void> disconnect();
  void clearError();
  void setAutoReconnect(bool enabled);

  void setConnecting(String deviceId, [String? deviceName]);
  void setConnected();
  void setDisconnected();
  void setError(Object error);

  /// A connect attempt on this slot failed with [error]. The slot holds no
  /// device afterwards but shows the failure, naming the device that failed
  /// so it can be tried again.
  void connectFailed(Object error);

  /// Show the imaging host's state of this slot, on a linked client.
  ///
  /// [readings] is the slot's `SlotReadings.decode` bound to the host's
  /// values, applied in the same state change as the connection half so a
  /// card rebuilds once per update.
  void mirrorHost({
    required DeviceConnectionState connectionState,
    required String? deviceId,
    required String? deviceName,
    required DeviceError? lastError,
    Object? Function(Object? current)? readings,
  });
}

/// The dome slot's readings, as the device layer writes them.
abstract interface class DomeSink implements DeviceConnectionNotifier {
  /// One telemetry read from the driver; a null field leaves the previous
  /// reading in place.
  void applyStatus({
    double? azimuth,
    ShutterStatus? shutterStatus,
    bool? isSlewing,
    bool? isAtHome,
    bool? isParked,
    bool? isSlaved,
  });
}

/// The weather slot's readings, as the device layer writes them.
abstract interface class WeatherSink implements DeviceConnectionNotifier {
  void updateConditions({
    double? temperature,
    double? humidity,
    double? pressure,
    double? cloudCover,
    double? dewPoint,
    double? windSpeed,
    double? windDirection,
    double? skyQuality,
    double? skyTemperature,
    double? rainRate,
    DateTime? sampledAt,
  });
}

/// The safety monitor slot's verdict, as the device layer writes it.
abstract interface class SafetyMonitorSink implements DeviceConnectionNotifier {
  void updateSafetyStatus(bool isSafe, {DateTime? checkedAt});
}

/// The "Connect All" sweep's progress, as the device layer reports it.
abstract interface class DeviceConnectProgressSink {
  void startSweep({String source});
  void record(DeviceConnectProgress event);
  void endSweep({DateTime? at});
}

/// The mount-versus-app site comparison waiting for the operator.
abstract interface class MountSitePrompt {
  void raise(MountSiteReconciliation comparison);

  /// Drops the prompt if it belongs to [deviceId].
  void clearFor(String deviceId);
}

/// The autofocus overlay, as a run reports to it.
abstract interface class AutofocusOverlaySink {
  void onAutofocusStarted();
  void onAutofocusCompleted(AutofocusResult result);
  void onAutofocusFailed(String error);
  void onAutofocusCancellationRequested();
  void onAutofocusCancelFailed();
  void onAutofocusCancelled();
}

/// The session's autofocus flag.
abstract interface class AutofocusingFlag {
  void setAutofocusing(bool isAutofocusing);
}

/// The guider, as an autofocus run resumes it.
abstract interface class GuideStarter {
  /// Starts guiding and waits for it to settle.
  Future<void> startGuiding();
}

/// The focuser backlash offer, told of each autofocus outcome.
abstract interface class FocuserBacklashOfferSink {
  void noteAutofocusOutcome({
    required String focuserId,
    String? failureMessage,
  });
}

/// What every device controller reads and writes outside itself. The
/// providers layer implements it over the app's state.
abstract interface class DevicePorts {
  /// Runs [emit] with the logger. Never throws: a log line must not mask
  /// the fault it reports.
  void log(void Function(LoggingService logger) emit);

  /// The logger itself; throws when the app is shutting down.
  LoggingService get logger;

  /// The slot of [type] as it stands now.
  DeviceSlotState<Object?> slot(DeviceType type);

  /// Where long-running commands show their progress.
  OperationsSink get operations;
}

/// The slot checks every controller makes before it commands a device.
extension DeviceSlotChecks on DevicePorts {
  /// The id of the device of [type] that is connected right now, or null.
  ///
  /// An equipment profile is connection intent, not live command authority:
  /// falling back to it while disconnected can send a command to a stale device
  /// on the current backend. So this reads only live connection state, and an
  /// empty id counts as no device.
  String? connectedDeviceId(DeviceType type) {
    final slot = this.slot(type);
    final deviceId = slot.deviceId;
    if (slot.connectionState == DeviceConnectionState.connected &&
        deviceId != null &&
        deviceId.isNotEmpty) {
      return deviceId;
    }
    return null;
  }

  /// Whether [deviceId] is still the connected device of [type]: the guard a
  /// long-running move or verify loop re-checks between polls, so a
  /// disconnect (or another device in the same slot) stops it.
  bool isStillConnectedTo(DeviceType type, String deviceId) {
    final slot = this.slot(type);
    return slot.connectionState == DeviceConnectionState.connected &&
        slot.deviceId == deviceId;
  }
}

/// Where the mount's state is written.
abstract interface class MountStateSink implements DeviceConnectionNotifier {
  void setSlewing(bool slewing);
  void setParked(bool parked);
  void setTracking(bool tracking);
  void setTrackingRate(TrackingRate rate);
  void setHoming(bool homing);
  void setHomeUnconfirmed(bool unconfirmed);
  void updatePosition(double ra, double dec, double? alt, double? az);
}

/// What `MountController` reads and writes.
abstract interface class MountPorts implements DevicePorts {
  MountState get mount;
  MountStateSink get mountSink;

  /// Writes the slew in progress (null: none). The writer stays bound to the
  /// state it was taken from.
  void Function(MountSlewProgress? progress) get slewProgress;

  /// The operator's standing answer to "move with the guider silent".
  bool get guiderSilentMoveAccepted;
  set guiderSilentMoveAccepted(bool accepted);

  /// Shows [message] to the operator as a warning.
  void warnOperator({required String title, required String message});

  MountSlewWatcherFactory get slewWatchers;
  MountHomeWatcherFactory get homeWatchers;
}

/// Where the rotator's state is written.
abstract interface class RotatorStateSink implements DeviceConnectionNotifier {
  void updatePosition(double position, {double? mechanicalPosition});
  void setMoving(bool moving);
  void setReversed(bool reversed);
}

/// What [RotatorController] reads and writes.
abstract interface class RotatorPorts implements DevicePorts {
  RotatorState get rotator;
  RotatorStateSink get rotatorSink;
}

/// Tells the operator, on [category]'s notification row.
typedef DeviceNotice =
    void Function(
      NotificationCategory category, {
      required String title,
      required String body,
      EventSeverity severity,
    });

/// Where the focuser's state is written.
abstract interface class FocuserStateSink implements DeviceConnectionNotifier {
  void updatePosition(int position);
  void updateTemperature(double temp);
  void setMoving(bool moving);

  /// Connected, with what the focuser reported on connect.
  void setConnectedReporting({
    required int? maxPosition,
    required double? stepSize,
    required bool isAbsolute,
    required bool hasTemperature,
  });
}

/// Hears of the focuser moves a filter's focus offset makes, which
/// temperature compensation does not judge.
abstract interface class OffsetMoveListener {
  void beginOffsetMove();

  /// The move ended having moved the focuser [appliedSteps] (0 when it
  /// failed).
  void endOffsetMove({required int appliedSteps});
}

/// What `FocuserController` reads and writes.
abstract interface class FocuserPorts implements DevicePorts {
  FocuserState get focuser;
  FocuserStateSink get focuserSink;
  FilterWheelState get filterWheel;

  /// The app settings, or null while they load.
  AppSettingsState? get appSettings;

  /// The general filter-offset table.
  ({Map<String, int> offsets}) get filterOffsets;

  OffsetMoveListener get offsetMoves;
}

/// Where the filter wheel's state is written.
abstract interface class FilterWheelStateSink
    implements DeviceConnectionNotifier {
  void setConnected({List<String>? filterNames});
  void setDeviceName(String deviceName);
  void updatePosition(int position);
  void setMoving(bool moving);
}

/// What `FilterWheelController` reads and writes.
abstract interface class FilterWheelPorts implements DevicePorts {
  FilterWheelState get filterWheel;
  FilterWheelStateSink get filterWheelSink;
  EquipmentProfileModel? get activeProfile;

  /// Filter names set for this session only, or null.
  List<String>? get sessionFilterNames;
}

/// Where each device's heartbeat health is written.
abstract interface class HeartbeatHealthSink {
  void applyHeartbeatStarted({required String deviceId});
  void applyStatusEvent({
    required String deviceId,
    required HeartbeatStatus status,
    int consecutiveFailures = 0,
    int? lastRttMs,
  });
  void applyReconnecting({
    required String deviceId,
    required int attempt,
    required int maxAttempts,
  });
  void applyReconnected({required String deviceId, required int afterAttempts});
  void clearDevice(String deviceId);
}

/// What `DeviceHeartbeatRouter` reads and writes.
abstract interface class HeartbeatPorts {
  void log(void Function(LoggingService logger) emit);
  HeartbeatHealthSink get heartbeatHealth;
}

/// Where the camera's own state is written.
abstract interface class CameraStateSink implements DeviceConnectionNotifier {
  void updateReadout({
    required int? gain,
    required int? offset,
    required int binX,
    required int binY,
  });
  void updateTemperature(double temp, [double? power]);
  void setCooling(bool? coolerOn);
  void setExposing(bool isExposing, {double? progress});
  void setWarming(bool isWarming);
  void setTargetTemp(double temp);
}

/// Where a device's reads are recorded as fresh or failed.
abstract interface class DeviceReadHealthSink {
  void recordSuccess(DeviceType type, String deviceId);
  void recordFailure(DeviceType type, String deviceId, Object error);
  void clear(DeviceType type);
}

/// Where each camera temperature reading is kept for the cooling chart.
abstract interface class TemperatureHistorySink {
  void addPoint(
    double temperature, {
    double? targetTemp,
    double? coolerPower,
    DateTime? at,
  });
}

/// What `CameraTemperaturePoller` reads and writes.
abstract interface class CameraTemperaturePorts {
  void log(void Function(LoggingService logger) emit);
  CameraStateSnapshot get camera;
  CameraStateSink get cameraSink;

  /// Whether a run could start now (none is going).
  bool get runCanStart;

  DeviceReadHealthSink get readHealth;
  TemperatureHistorySink get temperatureHistory;
  set coolingStatus(CoolingStatus status);
}

/// What `CameraWarmupController` reads and writes.
abstract interface class CameraWarmupPorts {
  void log(void Function(LoggingService logger) emit);
  CameraStateSnapshot get camera;
  CameraStateSink get cameraSink;

  /// The warmest set-point [deviceId]'s cooler reports it takes, or null.
  double? coolerMaxTempC(String deviceId);

  /// Whether a run holds the hardware now.
  bool get runOwnsHardware;

  CoolingSettings get coolingSettings;
  set coolingSettings(CoolingSettings settings);
}

/// Where the guider's state is written.
abstract interface class GuiderStateSink implements DeviceConnectionNotifier {
  void setGuiding(bool guiding);
}

/// Where the switch's channels are written.
abstract interface class SwitchStateSink implements DeviceConnectionNotifier {
  /// Show the switch as connected.
  void setConnected();

  void setChannels({
    required int count,
    List<String>? names,
    List<bool>? states,
    List<String>? descriptions,
    List<bool>? isBoolean,
    List<double>? values,
    List<double>? minValues,
    List<double>? maxValues,
    List<double>? steps,
    List<bool>? canWrite,
    DateTime? refreshedAt,
  });
  void setChannelState(int index, bool on);
  void setChannelValue(int index, double value);
}

/// What `SwitchChannelService` reads and writes.
abstract interface class SwitchChannelPorts {
  void log(void Function(LoggingService logger) emit);
  SwitchState get switchState;
  SwitchStateSink get switchSink;

  /// Whether [backend] is still the app's backend.
  bool isCurrentBackend(SkotiqBackend backend);
}

/// Every port the device controllers take.
abstract interface class DeviceControlPorts
    implements
        MountPorts,
        RotatorPorts,
        FocuserPorts,
        FilterWheelPorts,
        HeartbeatPorts,
        CameraTemperaturePorts,
        CameraWarmupPorts,
        SwitchChannelPorts {
  GuiderStateSink get guiderSink;

  /// The connection surface of [type]'s slot.
  DeviceConnectionNotifier connection(DeviceType type);
}
