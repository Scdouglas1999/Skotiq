/// Keys that were seeded by an earlier build and no longer have an owner.
///
/// A retired key is worse than a missing one: nothing writes it, so it keeps
/// its stale seed value forever, while every `.skbackup` holds the whole
/// `app_settings` table and the settings snapshot serves it. A schema step
/// drops each from every database when it retires, a backup's settings are
/// restored without them, and a linked client's write of one is refused.
const Set<String> retiredSettingKeys = {
  // Duplicated `autosave.sequence_enabled` with no UI, no reader, and the
  // opposite default.
  'auto_save_sequences',
  // Whether the cooler runs on connect is a per-profile decision
  // (`equipment_profiles.cool_on_connect`); this key had no reader that acted
  // on it, yet it shipped seeded 'On Connect'.
  'cooling_behavior',
  // Simulation mode is installed natively (debug builds only).
  'use_simulation_mode',
  // A failed autofocus never parks the rig or ends the run (owner rule),
  // so there is no failure action left to choose.
  'af_failure_action',
  // The switch for the science pipeline's second frame grader: a frame's
  // verdict is the run's grader's alone.
  'science.grading.auto_enabled',
  // The Guiding page's old dither and settle rows: every dither, start of
  // guiding and run reads the sequencer's dither rows (GuideSettle).
  'dither_scale',
  'settle_threshold',
  'settle_timeout',
  'settle_time',
};

/// Keys a schema step carries into the setting that replaced them and then
/// drops. A backup's copy is restored for that step to carry, so they are not
/// [retiredSettingKeys], but nothing writes them any more.
const Set<String> carriedSettingKeys = {
  // Schema 76 carries it into `calibration.auto_calibrate`.
  'dark_library.auto_subtract',
};
