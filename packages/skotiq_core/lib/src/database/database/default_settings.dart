part of '../database.dart';

/// Rows a fresh install starts with. An older database gains any that are
/// missing when it is opened.
final Map<String, String> _defaultSettings = {
  ...appSettingsInstallRows(),
  ...storeSettingsInstallRows(),
  // Read once by the calibration settings, which carry it into
  // `calibration.auto_calibrate`.
  'dark_library.auto_subtract': 'false',
  // Predictive autofocus defaults. See migration v31 + PredictiveAfService.
  'predictive_af.enabled': 'true',
  'predictive_af.min_samples_for_trust': '8',
  'predictive_af.high_confidence_threshold': '0.8',
  'predictive_af.low_confidence_threshold': '0.5',
  'predictive_af.drift_threshold_steps': '200',
  'predictive_af.drift_runs_before_warn': '5',
  // The active planning project; empty means none. The row exists from the
  // first open so the selection has somewhere to live before any project does.
  StoreSettings.activePlanningProject.prefix: '',
};

/// Set once a profile has been through the rule that made Your Sky opt-in.
final String skyAtlasOptInMigratedKey =
    StoreSettings.scienceSkyAtlasOptInMigrated.key;

/// "pending" while the one-time "Your sky is now off" notice is owed to the
/// user; "shown" once they have answered it.
final String skyAtlasOffNoticeKey = StoreSettings.scienceSkyAtlasOffNotice.key;
