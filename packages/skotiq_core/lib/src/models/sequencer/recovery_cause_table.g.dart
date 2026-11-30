// GENERATED from test_fixtures/recovery_causes.json
// by tool/generate_wire_tables.dart. Do not edit: change
// RecoveryCause (sequencer/src/recovery/policy.rs) and regenerate.

// dart format off

/// The label of each recovery cause without a payload, by kind.
const Map<String, String> recoveryCauseLabels = {
  'GuideStarLost': 'Guide star lost',
  'SlewFailed': 'Slew failed',
  'PlateSolveFailed': 'Plate-solve failed',
  'WeatherUnsafe': 'Weather unsafe',
  'MountTrackingLost': 'Mount tracking lost',
  'FocusDriftCritical': 'Critical focus drift',
  'ConsecutiveRejectsExceeded': 'Consecutive rejects',
  'DeviceDisconnected': 'Device disconnected',
};

/// The snake_case key analytics and the recovery history store
/// for each recovery cause, by kind.
const Map<String, String> recoveryCauseWireKeys = {
  'GuideStarLost': 'guide_star_lost',
  'SlewFailed': 'slew_failed',
  'PlateSolveFailed': 'plate_solve_failed',
  'WeatherUnsafe': 'weather_unsafe',
  'MountTrackingLost': 'mount_tracking_lost',
  'FocusDriftCritical': 'focus_drift_critical',
  'ConsecutiveRejectsExceeded': 'consecutive_rejects_exceeded',
  'DeviceDisconnected': 'device_disconnected',
  'Custom': 'custom',
};
