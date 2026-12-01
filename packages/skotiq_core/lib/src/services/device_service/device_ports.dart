import '../../models/backend/backend_types.dart';
import '../../models/equipment/equipment_models.dart';
import '../../models/operation_type.dart';
import '../../utils/logging_service.dart';
import '../mount_home_watcher.dart';
import '../mount_slew_watcher.dart';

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

/// Where the mount's state is written.
abstract interface class MountStateSink {
  void setSlewing(bool slewing);
  void setParked(bool parked);
  void setTracking(bool tracking);
  void setTrackingRate(TrackingRate rate);
  void setHoming(bool homing);
  void setHomeUnconfirmed(bool unconfirmed);
  void updatePosition(double ra, double dec, double? alt, double? az);
}

/// What [MountController] reads and writes.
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

/// Every port the device controllers take.
abstract interface class DeviceControlPorts implements MountPorts {}
