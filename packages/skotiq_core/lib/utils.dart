/// Small helpers of skotiq_core that depend on nothing else in the package.
///
/// Exports only files under `src/utils/`.
library;

export 'src/utils/endpoint_sanitizer.dart';
export 'src/utils/device_display_name.dart' show formatDeviceId;
export 'src/utils/device_id.dart' show isValidDeviceIdFormat;
// Single source of truth for device-identity logic: parsing, canonicalization,
// matching, and id-pattern friendly-name fallback.
export 'src/utils/device_id.dart'
    show
        DeviceId,
        DeviceDriverKind,
        canonicalGuiderId,
        isPhd2DeviceId,
        deviceIdsMatch,
        friendlyNameFromDeviceId,
        kBuiltinGuiderDisplayName,
        kBuiltinGuiderIdPrefix,
        builtinGuiderDeviceId,
        kSimulatorDeviceDisplayNames,
        kPhd2CanonicalId,
        kPhd2DisplayName;
export 'src/utils/coordinate_parser.dart';
export 'src/utils/sample_stats.dart';
export 'src/utils/atomic_file.dart';
export 'src/utils/resilient_poll_stream.dart';
export 'src/utils/poll_pace.dart';
export 'src/utils/dither_settle_presets.dart';
export 'src/utils/device_traits.dart';
export 'src/utils/export_target.dart';
export 'src/utils/local_time_of_day.dart';
export 'src/utils/remote_path.dart';
export 'src/utils/depthlock_reference_copies.dart';
export 'src/utils/scratch_frame_ledger.dart';
export 'src/utils/skotiq_data_directory.dart';
export 'src/utils/legacy_install_migration.dart';
export 'src/utils/host_paths.dart' show hostPathContext;
export 'src/utils/logging_service.dart';
export 'src/utils/async_scope.dart';
