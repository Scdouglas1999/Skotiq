import 'dart:async';
import 'dart:typed_data';

import 'package:skotiq_bridge/skotiq_bridge.dart'
    show
        CameraRecommendedSettings,
        MountSite,
        MountSiteCapabilities,
        MountTimeInfo;

import 'package:skotiq_remote_protocol/codec.dart';

import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart'
    show CalibratorStatus, CoverStatus, ShutterStatus;
import '../../models/equipment/guider_for_move.dart';
import '../../models/imaging/autofocus_request.dart';
import '../../models/imaging/imaging_models.dart' show FrameType;
import 'backend_role.dart';

/// Typed environmental telemetry shared by local FFI and remote HTTP
/// backends. Null fields mean the driver does not expose that sensor.
class HardwareWeatherConditions {
  final double? temperature;
  final double? humidity;
  final double? pressure;
  final double? cloudCover;
  final double? dewPoint;
  final double? windSpeed;
  final double? windDirection;
  final double? skyQuality;
  final double? skyTemperature;
  final double? rainRate;

  const HardwareWeatherConditions({
    this.temperature,
    this.humidity,
    this.pressure,
    this.cloudCover,
    this.dewPoint,
    this.windSpeed,
    this.windDirection,
    this.skyQuality,
    this.skyTemperature,
    this.rainRate,
  });
}

/// Optional capability implemented by backends that can read live weather
/// and safety-monitor state. It is deliberately separate from [DeviceBackend]
/// so lightweight test backends are not forced to fake safety telemetry.
abstract interface class EnvironmentalStatusBackend {
  Future<HardwareWeatherConditions> getHardwareWeatherConditions(
    String deviceId,
  );

  Future<bool> getHardwareSafetyStatus(String deviceId);
}

/// Live dome telemetry read back from the driver.
///
/// Mirrors the fields the native `api_get_dome_status` / headless
/// `GET /api/dome/status` already return. `shutterStatus` is the raw ASCOM
/// shutter code so both backends can map into it without importing the UI's
/// `ShutterStatus` enum:
/// 0 = open, 1 = closed, 2 = opening, 3 = closing, 4 = error. Anything else
/// (including a driver that does not implement the property) is reported as
/// `null` — "unknown" — never silently coerced to `closed`.
class HardwareDomeStatus {
  final double? azimuth;
  final double? altitude;
  final int? shutterStatus;
  final bool isSlewing;
  final bool isAtHome;
  final bool isParked;
  final bool isSlaved;

  const HardwareDomeStatus({
    this.azimuth,
    this.altitude,
    this.shutterStatus,
    this.isSlewing = false,
    this.isAtHome = false,
    this.isParked = false,
    this.isSlaved = false,
  });

  /// The card's view of [reading]. A driver with no shutter
  /// (`canSetShutter` false) leaves the shutter unknown rather than closed.
  factory HardwareDomeStatus.fromReading(DomeStatusReading reading) =>
      HardwareDomeStatus(
        azimuth: reading.azimuth,
        altitude: reading.altitude,
        shutterStatus: reading.canSetShutter
            ? _shutterCode(reading.shutter)
            : null,
        isSlewing: reading.slewing,
        isAtHome: reading.atHome,
        isParked: reading.atPark,
        isSlaved: reading.isSlaved,
      );

  static int? _shutterCode(ShutterStatus state) => switch (state) {
    ShutterStatus.open => 0,
    ShutterStatus.closed => 1,
    ShutterStatus.opening => 2,
    ShutterStatus.closing => 3,
    ShutterStatus.error => 4,
    ShutterStatus.unknown => null,
  };
}

/// Optional capability implemented by backends that can read live dome state.
///
/// Separate from [DeviceBackend] for the same reason as
/// [EnvironmentalStatusBackend]: lightweight test backends must not be forced
/// to fake dome telemetry.
///
/// Backs the dome card's azimuth / shutter readouts and the Open/Close Shutter
/// label, which read hardware state rather than the last command sent.
abstract interface class DomeStatusBackend {
  Future<HardwareDomeStatus> getHardwareDomeStatus(String deviceId);
}

/// A dome's status as its driver reports it: every field of the native
/// reading, the shutter included when the driver has none
/// ([HardwareDomeStatus] is the dome card's narrower view of it).
class DomeStatusReading {
  final bool connected;
  final double azimuth;
  final double? altitude;
  final ShutterStatus shutter;
  final bool slewing;
  final bool atHome;
  final bool atPark;
  final bool canSetAltitude;
  final bool canSetAzimuth;
  final bool canSetShutter;
  final bool canSlave;
  final bool isSlaved;

  const DomeStatusReading({
    required this.connected,
    required this.azimuth,
    required this.altitude,
    required this.shutter,
    required this.slewing,
    required this.atHome,
    required this.atPark,
    required this.canSetAltitude,
    required this.canSetAzimuth,
    required this.canSetShutter,
    required this.canSlave,
    required this.isSlaved,
  });

  /// The body of `GET /api/dome/status` (the host adds `deviceId`). The web
  /// dashboard reads the same keys: slaving is `canSyncToMount` and
  /// `syncEnabled` there.
  factory DomeStatusReading.fromJson(Map<String, dynamic> json) {
    const row = 'dome status';
    return DomeStatusReading(
      connected: requiredBool(json, 'connected', row),
      azimuth: requiredDouble(json, 'azimuth', row),
      altitude: optionalDouble(json, 'altitude', row),
      shutter: requiredEnum(json, 'shutterState', row, ShutterStatus.values),
      slewing: requiredBool(json, 'slewing', row),
      atHome: requiredBool(json, 'atHome', row),
      atPark: requiredBool(json, 'atPark', row),
      canSetAltitude: requiredBool(json, 'canSetAltitude', row),
      canSetAzimuth: requiredBool(json, 'canSetAzimuth', row),
      canSetShutter: requiredBool(json, 'canSetShutter', row),
      canSlave: requiredBool(json, 'canSyncToMount', row),
      isSlaved: requiredBool(json, 'syncEnabled', row),
    );
  }

  Map<String, Object?> toJson() => {
    'connected': connected,
    'shutterState': shutter.name,
    'azimuth': azimuth,
    'altitude': altitude,
    'slewing': slewing,
    'atHome': atHome,
    'atPark': atPark,
    'canSetAltitude': canSetAltitude,
    'canSetAzimuth': canSetAzimuth,
    'canSetShutter': canSetShutter,
    'canSyncToMount': canSlave,
    'syncEnabled': isSlaved,
  };
}

/// One channel of a switch device as the driver describes it.
class SwitchChannelInfo {
  final int index;
  final String name;
  final String description;
  final bool isBoolean;
  final double minValue;
  final double maxValue;
  final double step;
  final bool canWrite;

  const SwitchChannelInfo({
    required this.index,
    required this.name,
    required this.description,
    required this.isBoolean,
    required this.minValue,
    required this.maxValue,
    required this.step,
    required this.canWrite,
  });
}

/// A cover/calibrator's status as its driver reports it.
class CoverCalibratorReading {
  final bool connected;
  final CoverStatus cover;
  final CalibratorStatus calibrator;
  final int brightness;
  final int maxBrightness;

  const CoverCalibratorReading({
    required this.connected,
    required this.cover,
    required this.calibrator,
    required this.brightness,
    required this.maxBrightness,
  });
}

/// Reads and writes of the accessories this process drives, by device id:
/// domes, switches and cover/calibrators. Implemented by the backend that owns
/// the device drivers; the host's API answers from it.
abstract interface class AccessoryDeviceBackend {
  Future<DomeStatusReading> readDomeStatus(String deviceId);

  /// The switch's channel count as the driver states it, and its channels.
  Future<({int count, List<SwitchChannelInfo> channels})> readSwitchChannels(
    String deviceId,
  );

  /// The live value of channel [switchId].
  Future<double> readSwitchValue(String deviceId, int switchId);

  /// How many channels the switch has.
  Future<int> switchChannelCount(String deviceId);

  /// The name the driver gives channel [switchId].
  Future<String> switchChannelName(String deviceId, int switchId);

  /// Whether boolean channel [switchId] is on.
  Future<bool> readSwitchState(String deviceId, int switchId);

  Future<void> writeSwitchState(String deviceId, int switchId, bool state);

  Future<void> writeSwitchValue(String deviceId, int switchId, double value);

  Future<CoverCalibratorReading> readCoverCalibrator(String deviceId);
}

/// A known quirk of a device model and the workaround the driver applies for
/// it, as the native quirk table lists it.
class DeviceQuirk {
  const DeviceQuirk({required this.category, required this.description});

  /// What the quirk concerns: `Temperature`, `Position`, `Timing`,
  /// `Discovery` or `Camera`.
  final String category;

  /// The workaround in a short phrase, e.g. `500ms delay after move`.
  final String description;

  Map<String, dynamic> toJson() => {
    'category': category,
    'description': description,
  };

  factory DeviceQuirk.fromJson(Map<String, dynamic> json) => DeviceQuirk(
    category: json['category'] as String,
    description: json['description'] as String,
  );
}

/// Backends that can list the workarounds their drivers apply to a connected
/// device. Separate from [DeviceBackend] so test backends need not answer.
abstract interface class DeviceQuirksBackend {
  /// The quirks applied to [deviceId], empty when there are none.
  Future<List<DeviceQuirk>> deviceQuirks(String deviceId);
}

/// Backends whose camera drivers take each frame at the gain, offset and
/// read mode the frame names, else at the defaults stated here.
abstract interface class CameraFrameDefaultsBackend {
  /// What camera [deviceId] takes a frame at when the frame does not name
  /// it. Null leaves the camera's own value.
  void stateCameraFrameDefaults(
    String deviceId, {
    int? gain,
    int? offset,
    String? readoutMode,
  });
}

/// Backends that run the vendor camera SDKs in this process.
abstract interface class VendorSdkBackend {
  /// Whether the QHY SDK library loaded on this computer.
  Future<bool> qhySdkAvailable();

  /// Whether device scans ask the QHY SDK for cameras and filter wheels, for
  /// the life of this process. Open connections are not touched.
  Future<void> setQhyDiscoveryEnabled(bool enabled);
}

/// Role interface covering driver-bound device operations.
///
/// What this role owns:
///   * Device discovery (native, INDI, Alpaca, ASCOM).
///   * Connect / disconnect of any device the suite supports.
///   * Per-device-class control: camera, mount, focuser + autofocus, filter
///     wheel, rotator.
///   * Per-device capability + status queries.
///   * Device health / heartbeat monitoring.
///
/// What this role deliberately does NOT own:
///   * The event stream — see [DiagnosticsBackend].
///   * Image processing / plate solving — see [ImagingBackend]. Camera
///     capture lives here (it is a device command); turning pixel buffers
///     into stats, stretches, debayers, or solved coordinates lives in
///     [ImagingBackend].
///   * Guiding control (PHD2 + generic guider) — see [GuidingBackend].
///   * Sequencer / recovery / checkpoint — see [SequencerBackend].
///
/// Note: autofocus is included here despite straddling focuser + camera —
/// it is initiated against a focuser device id, the autofocus loop is
/// owned by the focuser/camera drivers in Rust, and the orchestration is
/// stateless from the Dart side.
abstract class DeviceBackend implements BackendRole {
  Future<List<DeviceInfo>> discoverDevices(DeviceType deviceType);

  Future<List<DeviceInfo>> discoverIndiAtAddress(String host, int port);

  Future<List<DeviceInfo>> discoverAlpacaAtAddress(String host, int port);

  /// Connect to a device.
  ///
  /// [expectedModel] names the model the caller wants at [deviceId] (the
  /// profile's saved device name). Ids such as `native:zwo:1` are positions
  /// on the bus, so the host refuses a device that answers as another model,
  /// rather than binding, say, the guide camera as the main camera after the
  /// USB bus enumerates the cameras in another order. A linked client leaves
  /// it to the host, which applies its own profile.
  Future<void> connectDevice(
    DeviceType deviceType,
    String deviceId, {
    String? expectedModel,
  });

  Future<void> disconnectDevice(DeviceType deviceType, String deviceId);

  Future<List<DeviceInfo>> getConnectedDevices();

  /// Force an immediate hot-plug re-enumeration on the *active backend's host*.
  ///
  /// This is the backend-routed cousin of [discoverDevices]: where discovery
  /// returns a snapshot list, rescan re-walks the native vendor SDKs and (on
  /// Windows) the ASCOM registry on the host, invalidates the host-side
  /// discovery cache, and emits `device_discovered` / `device_lost` events for
  /// any deltas. Wired to the equipment-screen "Rescan equipment" button.
  ///
  /// This is a backend op and not a direct `bridge_api` FFI call because on a
  /// remote client (phone) a direct FFI call rescans the *phone's* empty local
  /// backend and falsely reports success. Routing through the active backend
  /// makes rescan reach the HOST that actually owns the hardware buses.
  ///
  /// Completes when the host-side diff pass finishes. The UI awaits this for
  /// its spinner and only reports success on genuine completion. Throws if the
  /// routed call fails (e.g. transport error on a remote client), so the
  /// failure reaches the operator instead of a success toast.
  Future<void> rescanDevices();

  /// Start a camera exposure
  ///
  /// [gain] and [offset] are optional - if null, the camera's current/default
  /// settings will be used. This supports cameras that don't have adjustable gain/offset.
  Future<void> cameraStartExposure({
    required String deviceId,
    required double exposureTime,
    required FrameType frameType,
    int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    int? x,
    int? y,
    int? width,
    int? height,
  });

  Future<void> cameraAbortExposure(String deviceId);

  Future<CapturedImageResult?> cameraGetLastImage(String deviceId);

  /// Capture a live-view preview JPEG from the camera when the driver supports it.
  ///
  /// Throws [SkotiqError] when the driver rejects the operation. Remote
  /// clients should treat HTTP 503 from the headless host as "preview unavailable".
  Future<Uint8List> cameraLiveViewFrame(String deviceId);

  /// Get the last captured raw image data (u16 pixels) for a specific device
  Future<List<int>> getLastRawImageData(String deviceId);

  /// Clear stored image data for a specific device
  /// This frees memory when a camera is disconnected or when explicitly requested
  Future<void> clearDeviceImage(String deviceId);

  Future<void> cameraSetCooling({
    required String deviceId,
    required bool enabled,
    double? targetTemp,
  });

  /// The captures cameras are keeping because their download failed,
  /// oldest first.
  Future<List<RetainedCapture>> cameraRetainedCaptures();

  /// Read a kept capture off its camera and save the camera's file on the
  /// host. Answers the path it was saved to there.
  Future<String> cameraRetrieveRetainedCapture(
    String deviceId,
    String location,
  );

  Future<void> cameraSetGain(String deviceId, int gain);

  Future<void> cameraSetOffset(String deviceId, int offset);

  /// Query the camera SDK for manufacturer-recommended gain/offset values.
  ///
  /// Returns a [CameraRecommendedSettings] with whatever the vendor SDK
  /// reports. All fields are `null` on cameras whose SDK does not expose
  /// per-camera recommendations (Touptek, Player One, Atik, FLI, Moravian,
  /// ASCOM, Alpaca, INDI, gphoto2/Fujifilm). Callers MUST treat `null` as
  /// "no recommendation available" and never fabricate values.
  Future<CameraRecommendedSettings> cameraGetRecommendedSettings(
    String deviceId,
  );

  /// Slews to the coordinates, stopping the guider first ([GuiderForMove]).
  /// Throws [GuiderNotAnsweringException] when the guider does not answer,
  /// unless [guiderSilentOk] says the operator chose to move anyway.
  Future<GuiderForMove> mountSlewToCoordinates(
    String deviceId,
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  });

  Future<void> mountSync(String deviceId, double ra, double dec);

  /// Parks the mount, stopping the guider first ([GuiderForMove]); a guider
  /// that does not answer never keeps the mount from parking. A park
  /// [forSafety] (weather, an unsafe rig) does not ask the guider at all.
  Future<GuiderForMove> mountPark(String deviceId, {bool forSafety = false});

  Future<void> mountUnpark(String deviceId);

  Future<void> mountSetTracking(String deviceId, bool enabled);

  Future<void> mountPulseGuide({
    required String deviceId,
    required String direction,
    required int durationMs,
  });

  Future<void> mountAbort(String deviceId);

  Future<dynamic> mountGetStatus(String deviceId);

  /// Set mount tracking rate (0=Sidereal, 1=Lunar, 2=Solar, 3=King)
  Future<void> mountSetTrackingRate(String deviceId, int rate);

  /// Move mount axis at specified rate (degrees/second)
  /// axis: 0=RA/Azimuth (primary), 1=Dec/Altitude (secondary)
  /// rate: degrees per second (positive = N/E, negative = S/W), 0 to stop
  /// rateIndex: one of the mount's fixed move rates
  /// ([MountMoveRate.index]); the mount then takes only the sign of [rate]
  Future<void> mountMoveAxis(
    String deviceId,
    int axis,
    double rate, {
    int? rateIndex,
  });

  /// Slew mount to alt/az coordinates (altitude in degrees, azimuth in
  /// degrees), under the same guider rule as [mountSlewToCoordinates].
  Future<GuiderForMove> mountSlewAltAz(
    String deviceId,
    double altitude,
    double azimuth, {
    bool guiderSilentOk = false,
  });

  /// Sends the mount home, stopping the guider first ([GuiderForMove]); a
  /// guider that does not answer never keeps the mount from homing.
  Future<GuiderForMove> mountFindHome(String deviceId);

  /// Store the mount's current position as its park position. Nothing moves.
  /// Refused natively when the driver cannot set park (`canSetPark` false) or
  /// the mount is slewing.
  Future<void> mountSetPark(String deviceId);

  /// Which site/time directions this mount's driver can actually honour.
  Future<MountSiteCapabilities> mountSiteCapabilities(String deviceId);

  /// The site the mount itself is configured for. Longitude is EAST-positive.
  Future<MountSite> mountGetSite(String deviceId);

  /// Write a site into the mount. Longitude is EAST-positive.
  Future<void> mountSetSite(
    String deviceId,
    double latitudeDeg,
    double longitudeDeg,
    double? elevationM,
  );

  /// The mount's own clock.
  Future<MountTimeInfo> mountGetTime(String deviceId);

  /// Write a clock into the mount. [utcOffsetHours] is east of UTC in the
  /// ordinary sense: US Eastern Standard is -5.0.
  Future<void> mountSetTime(
    String deviceId,
    int utcUnixSeconds,
    double utcOffsetHours,
  );

  Future<void> focuserMoveTo(String deviceId, int position);

  Future<void> focuserMoveRelative(String deviceId, int delta);

  Future<void> focuserHalt(String deviceId);

  /// Run autofocus
  /// Returns the full autofocus result including focus curve data
  Future<AutofocusResult> autofocusStart(AutofocusRequest request);

  Future<void> autofocusCancel();

  /// Measure the focuser's backlash by scanning focus twice, approaching
  /// every point from below on one pass and from above on the other.
  ///
  /// Returns the outcome JSON native produced, unaltered — the evidence, the
  /// confidence with its grounds, or a tagged refusal with the remedy already
  /// worded for the operator. It travels as JSON rather than as a parsed model
  /// so the remote hop and the headless route relay exactly what the routine
  /// concluded, and [FocuserBacklashResult.tryParse] stays the single place
  /// that reads it.
  ///
  /// A refusal comes back here, not as an exception: the run happened and
  /// reached a conclusion, which is that no figure is warranted. An exception
  /// means the run could not happen.
  Future<String> focuserBacklashCalibrationStart({
    required String deviceId,
    required String cameraId,
    required String configJson,
  });

  /// Ask a running backlash calibration to stop. The routine returns the
  /// focuser to where the operator left it before reporting the cancellation.
  Future<void> focuserBacklashCalibrationCancel();

  /// What a backlash calibration would cost, without running it, as the plan
  /// JSON native produced.
  Future<String> focuserBacklashCalibrationPlan({
    required String configJson,
    required int centerPosition,
  });

  Future<void> filterWheelSetPosition(String deviceId, int position);

  Future<List<String>> filterWheelGetNames(String deviceId);

  Future<void> filterWheelSetNames(String deviceId, List<String> names);

  Future<void> filterWheelSetByName(String deviceId, String name);

  Future<void> rotatorMoveTo(String deviceId, double angle);

  Future<void> rotatorMoveRelative(String deviceId, double delta);

  Future<double> rotatorGetAngle(String deviceId);

  Future<void> rotatorHalt(String deviceId);

  /// Set the rotator's reverse-direction flag (IRotatorV3 `Reverse`,
  /// Alpaca `reverse`, INDI `ROTATOR_REVERSE`). Only valid when the driver
  /// reports `canReverse`.
  Future<void> rotatorSetReverse(String deviceId, bool reverse);

  /// Sync the rotator's reported sky position-angle (degrees) to [pa] without
  /// moving the hardware. Why a separate method from [rotatorMoveTo]: ASCOM
  /// IRotatorV3 distinguishes Sync (offset-only) from MoveAbsolute (motion);
  /// the "Sync to image PA" plate-solve workflow needs the Sync semantic.
  Future<void> rotatorSyncToPa(String deviceId, double pa);

  Future<void> domeOpenShutter(String deviceId);

  Future<void> domeCloseShutter(String deviceId);

  /// Slew the dome to an azimuth (degrees)
  Future<void> domeSlewToAzimuth(String deviceId, double azimuth);

  /// Enable/disable dome-mount slaving (slewing the dome with the mount)
  Future<void> domeSetSlaved(String deviceId, bool slaved);

  Future<void> domePark(String deviceId);

  /// Move the dome to its home position. ASCOM domes have no explicit unpark
  /// verb; finding home releases the parked state (standard ASCOM behaviour).
  Future<void> domeFindHome(String deviceId);

  Future<void> domeAbortSlew(String deviceId);

  Future<void> coverOpen(String deviceId);

  Future<void> coverClose(String deviceId);

  Future<void> calibratorOn(String deviceId, int brightness);

  Future<void> calibratorOff(String deviceId);

  Future<CameraStatus> getCameraStatus(String deviceId);

  Future<MountStatus> getMountStatus(String deviceId);

  Future<FocuserStatus> getFocuserStatus(String deviceId);

  Future<FilterWheelStatus> getFilterWheelStatus(String deviceId);

  Future<RotatorStatus> getRotatorStatus(String deviceId);

  /// Get camera capabilities
  /// Returns null if the device is not connected or capabilities unavailable
  Future<CameraCapabilities?> getCameraCapabilities(String deviceId);

  /// Get mount capabilities
  /// Returns null if the device is not connected or capabilities unavailable
  Future<MountCapabilities?> getMountCapabilities(String deviceId);

  /// Get focuser capabilities
  /// Returns null if the device is not connected or capabilities unavailable
  Future<FocuserCapabilities?> getFocuserCapabilities(String deviceId);

  /// Get filter wheel capabilities
  /// Returns null if the device is not connected or capabilities unavailable
  Future<FilterWheelCapabilities?> getFilterWheelCapabilities(String deviceId);

  /// Get rotator capabilities
  /// Returns null if the device is not connected or capabilities unavailable
  Future<RotatorCapabilities?> getRotatorCapabilities(String deviceId);

  /// The device types this backend's native side reconnects by itself once
  /// their heartbeat is lost. Whoever else reconnects devices leaves these
  /// alone, or the two connect the same device at once. Empty for a backend
  /// that does not run the rig's devices.
  Set<DeviceType> get nativeReconnectedDeviceTypes;

  /// Check device health status
  ///
  /// Returns the last successful communication timestamp and whether
  /// the device is currently responding to heartbeat checks.
  ///
  /// # Arguments
  /// * `deviceId` - The unique identifier for the device
  ///
  /// # Returns
  /// A tuple of (last_successful_timestamp_ms, is_healthy)
  Future<(int, bool)> getDeviceHealth(String deviceId);
}
