// The Equipment group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `connection` Settings section.
enum ConnectionRows with SettingsRowEntry {
  settingsConnection(SettingsRowText.translated('settingsConnection')),
  serverStatus(SettingsRowText.translated('connectionServerStatus')),
  statusRow(SettingsRowText.translated('connectionStatusRow')),
  serverAddress(
    SettingsRowText.translated(
      'connectionServerAddress',
      subtitle: 'connectionServerAddressDesc',
    ),
  ),
  fullControl(
    SettingsRowText.translated(
      'connectionFullControl',
      subtitle: 'connectionFullControlDesc',
    ),
  ),
  workLocally(
    SettingsRowText.translated(
      'connectionWorkLocally',
      subtitle: 'connectionWorkLocallyDesc',
    ),
  ),
  discovery(SettingsRowText.translated('connectionDiscovery')),
  indiAddress(SettingsRowText.translated('connectionIndiAddress')),
  indiOnStartup(
    SettingsRowText.translated(
      'connectionIndiOnStartup',
      subtitle: 'connectionIndiOnStartupDesc',
    ),
  ),
  alpacaAddress(SettingsRowText.translated('connectionAlpacaAddress')),
  alpacaOnStartup(
    SettingsRowText.translated(
      'connectionAlpacaOnStartup',
      subtitle: 'connectionAlpacaOnStartupDesc',
    ),
  ),
  qhy(SettingsRowText.translated('connectionQhy')),
  remoteFeatures(SettingsRowText.translated('connectionRemoteFeatures')),
  refreshHost(
    SettingsRowText.translated(
      'connectionRefreshHost',
      subtitle: 'connectionRefreshHostDesc',
    ),
  );

  const ConnectionRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `equipment-profiles` Settings section.
enum EquipmentProfilesRows with SettingsRowEntry {
  profiles(SettingsRowText('Profiles')),
  profileIdentity(SettingsRowText('Profile identity')),
  setAsActiveProfile(SettingsRowText('Set as the active profile on startup')),
  opticalTrain(SettingsRowText('Optical train')),
  focalLengthMm(SettingsRowText('Focal length (mm)')),
  apertureMm(SettingsRowText('Aperture (mm)')),
  reducerBarlowFactor(SettingsRowText('Reducer or barlow factor')),
  storedProfile(SettingsRowText('stored in the profile')),
  devices(SettingsRowText('Devices')),
  cameraDefaults(SettingsRowText('Camera defaults'));

  const EquipmentProfilesRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `phd2-guiding` Settings section.
enum Phd2GuidingRows with SettingsRowEntry {
  phd2Guiding(SettingsRowText('PHD2 guiding')),
  phd2Connection(SettingsRowText('PHD2 connection')),
  host(SettingsRowText('Host', subtitle: 'PHD2 server hostname or IP address')),
  port(SettingsRowText('Port', subtitle: 'PHD2 server port (default: 4400)')),
  phd2ExecutablePath(SettingsRowText('PHD2 executable path')),
  testConnection(SettingsRowText('Test connection')),
  information(SettingsRowText('Information'));

  const Phd2GuidingRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `plate-solving` Settings section.
enum PlateSolvingRows with SettingsRowEntry {
  plateSolving(SettingsRowText('Plate solving')),
  astap(SettingsRowText('ASTAP')),
  astapExecutable(SettingsRowText('ASTAP executable')),
  astapCatalogDirectory(SettingsRowText('ASTAP catalog directory')),
  verifyAstap(SettingsRowText('Verify ASTAP')),
  astrometryNet(SettingsRowText('Astrometry.net')),
  solveFieldExecutable(SettingsRowText('solve-field executable')),
  verifyAstrometryNet(SettingsRowText('Verify Astrometry.net')),
  activeSolver(SettingsRowText('Active solver')),
  fastOfflineSolverRecommended(
    SettingsRowText('Fast offline solver: recommended for almost all setups.'),
  ),
  localSolveFieldSlower(
    SettingsRowText('Local solve-field. Slower but useful on Linux/macOS.'),
  ),
  tryAstapFirstFall(
    SettingsRowText(
      'Try ASTAP first; fall back to Astrometry.net if ASTAP fails or is missing.',
    ),
  ),
  installAstap(SettingsRowText('Install ASTAP')),
  downloadStarCatalog(SettingsRowText('Download a star catalog')),
  clickReScan(SettingsRowText('Click re-scan')),
  solveParameters(SettingsRowText('Solve parameters')),
  loading(
    SettingsRowText.status(
      'Loading…',
      subtitle: 'Reading saved solve parameters',
    ),
  ),
  failedLoadSolveParameters(
    SettingsRowText.status('Failed to load solve parameters'),
  ),
  timeout(
    SettingsRowText(
      'Timeout',
      subtitle: 'Maximum time to attempt a solve before giving up',
    ),
  ),
  searchRadius(
    SettingsRowText(
      'Search radius',
      subtitle: 'How far around the expected position to search',
    ),
  ),
  blindSolve(
    SettingsRowText(
      'Blind solve',
      subtitle:
          'When a search around the mount, target or last solve finds nothing, or no position is known, search the whole sky. Off: solves only search around a position',
    ),
  ),
  syncMountWhenCentering(
    SettingsRowText(
      'Sync mount when centering',
      subtitle:
          'Sync the mount to each solved position so Slew & Center converges. Turn off only for mounts that build a pointing model from syncs',
    ),
  ),
  centeringTolerance(
    SettingsRowText(
      'Centering tolerance',
      subtitle:
          "Default: 5 arcseconds. How close to the target a centering must land. The Center step, the recenters during a run and centering started by hand all use it; the solve exposure is the equipment profile's centering exposure.",
    ),
  ),
  centeringCloseEnough(
    SettingsRowText(
      'Accept close enough',
      subtitle:
          'Default: 1 (off). When the attempts run out or stop closing in, accept a centering that is within this many times the tolerance, with a note, instead of failing it. At 3 and a 5 arcsecond tolerance, a centering that ends 12 arcseconds off is accepted.',
    ),
  );

  const PlateSolvingRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `autofocus` Settings section.
enum AutofocusRows with SettingsRowEntry {
  autofocus(SettingsRowText('Autofocus')),
  useFilterOffsets(
    SettingsRowText(
      'Use filter offsets',
      subtitle: 'Apply focus offsets when changing filters',
    ),
  ),
  initialOffsetSteps(
    SettingsRowText(
      'Initial offset steps',
      subtitle: 'Steps out from center for V-curve',
    ),
  ),
  autofocusMethod(SettingsRowText('Autofocus method')),
  curveFittingStrategy(SettingsRowText('Curve fitting strategy')),
  stepSize(
    SettingsRowText(
      'Step size',
      subtitle: 'Focuser steps between measurement points',
    ),
  ),
  exposureTime(
    SettingsRowText('Exposure time', subtitle: 'Default AF frame exposure'),
  ),
  disableGuidingDuringAf(
    SettingsRowText(
      'Disable guiding during AF',
      subtitle: 'Stop autoguider while focusing',
    ),
  ),
  numberAttempts(
    SettingsRowText('Number of attempts', subtitle: 'Retry count on failure'),
  ),
  useBrightestNStars(
    SettingsRowText(
      'Use brightest n stars',
      subtitle:
          'Default 10. 0 uses every detected star; faint ones skew the HFR',
    ),
  ),
  outerCropRatio(
    SettingsRowText(
      'Outer crop ratio',
      subtitle: 'Must be greater than the inner crop ratio',
    ),
  ),
  innerCropRatio(
    SettingsRowText(
      'Inner crop ratio',
      subtitle: 'Central exclusion; must be smaller than outer',
    ),
  ),
  binning(SettingsRowText('Binning')),
  r2Threshold(
    SettingsRowText(
      'R² threshold',
      subtitle: 'Minimum acceptable curve fit quality',
    ),
  ),
  hfrToleranceFailure(SettingsRowText('HFR tolerance on failure')),
  focuserSettleTime(
    SettingsRowText('Focuser settle time', subtitle: 'Wait after focuser move'),
  ),
  exposuresPerPoint(
    SettingsRowText(
      'Exposures per point',
      subtitle: 'Frames to average per focus position',
    ),
  ),
  backlashCompensation(SettingsRowText('Backlash compensation')),
  behavior(SettingsRowText('Behavior')),
  autofocusFilterSettings(SettingsRowText('Autofocus filter settings')),
  noFilterWheelConnected(
    SettingsRowText.status(
      'No filter wheel connected',
      subtitle:
          'Connect a filter wheel to configure per-filter autofocus settings.',
    ),
  ),
  designatedAutofocusFilter(
    SettingsRowText(
      'Designated autofocus filter',
      subtitle: 'Filter to switch to for AF runs',
    ),
  ),
  predictiveAutofocus(SettingsRowText('Predictive autofocus')),
  gates(SettingsRowText('Gates')),
  autoLearnFocusModels(
    SettingsRowText(
      'Auto-learn focus models',
      subtitle:
          'When enabled, each successful AF run appends a sample to the matching (camera, filter) model and re-fits the regression on every insert.',
    ),
  ),
  minimumSamplesTrust(
    SettingsRowText(
      'Minimum samples for trust',
      subtitle:
          'Below this count, even a high-R² model still forces a real AF sweep so the predictor cannot lock onto a tiny sample window by coincidence.',
    ),
  ),
  highConfidenceThresholdR2(
    SettingsRowText(
      'High-confidence threshold (R²)',
      subtitle: 'R² ≥ this → apply prediction directly.',
    ),
  ),
  lowConfidenceThresholdR2(
    SettingsRowText(
      'Low-confidence threshold (R²)',
      subtitle: 'R² < this → force a real AF sweep.',
    ),
  ),
  driftThresholdSteps(
    SettingsRowText(
      'Drift threshold (steps)',
      subtitle:
          'How many focuser steps a prediction can be off before counting as a "bad" run for drift tracking.',
    ),
  ),
  badRunsBeforeWarning(
    SettingsRowText(
      'Bad runs before warning',
      subtitle:
          'Consecutive bad predictions required before the app surfaces a re-train notification.',
    ),
  ),
  learnedModels(SettingsRowText('Learned models')),
  focusModel(SettingsRowText('Focus model'));

  const AutofocusRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `calibration` Settings section.
enum CalibrationRows with SettingsRowEntry {
  calibrationDarkroom(SettingsRowText('Calibration is in the Darkroom'));

  const CalibrationRows(this.text);

  @override
  final SettingsRowText text;
}
