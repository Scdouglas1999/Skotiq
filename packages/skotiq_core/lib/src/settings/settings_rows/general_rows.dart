// The General group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `general` Settings section.
enum GeneralRows with SettingsRowEntry {
  pageTitle(SettingsRowText.translated('generalTitle')),
  startup(SettingsRowText.translated('generalStartup')),
  startMinimized(
    SettingsRowText.translated(
      'generalStartMinimized',
      subtitle: 'generalStartMinimizedDesc',
    ),
  ),
  autoConnect(
    SettingsRowText.translated(
      'generalAutoConnect',
      subtitle: 'generalAutoConnectDesc',
    ),
  ),
  behavior(SettingsRowText.translated('generalBehavior')),
  confirmBeforeClosing(
    SettingsRowText.translated(
      'generalConfirmBeforeClosing',
      subtitle: 'generalConfirmBeforeClosingDesc',
    ),
  );

  const GeneralRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `appearance` Settings section.
enum AppearanceRows with SettingsRowEntry {
  appearance(SettingsRowText('Appearance')),
  theme(SettingsRowText('Theme')),
  themeDarkDefault(
    SettingsRowText(
      'Theme',
      subtitle:
          'Dark is the default at the telescope. Light suits daytime planning. Red night for the field.',
    ),
  ),
  accent(
    SettingsRowText(
      'Accent',
      subtitle:
          'Red night is monochrome red, so the accent has no effect while it is selected. Your accent applies again on the Dark and Light themes.',
    ),
  ),
  accentUsedPrimary(
    SettingsRowText(
      'Accent',
      subtitle:
          'Used for the primary action, selection and links. Nothing else.',
    ),
  ),
  display(SettingsRowText('Display')),
  textSize(
    SettingsRowText('Text size', subtitle: 'Scales every label and readout.'),
  ),
  uiScale(
    SettingsRowText(
      'UI scale',
      subtitle:
          'Auto follows the display. Compact (0.8×) for a laptop at the scope, Large (1.2×) or Extra large (1.4×) for a wall display.',
    ),
  ),
  startNavigationRailCollapsed(
    SettingsRowText('Start with the navigation rail collapsed'),
  ),
  glanceMode(
    SettingsRowText(
      'Glance mode',
      subtitle: 'Enlarges status readouts so they read from across the room.',
    ),
  ),
  generalLanguage(
    SettingsRowText.translated(
      'generalLanguage',
      subtitle: 'generalLanguageDesc',
    ),
  );

  const AppearanceRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `location` Settings section.
enum LocationRows with SettingsRowEntry {
  location(SettingsRowText('Location')),
  coordinates(SettingsRowText('Coordinates')),
  searchPlace(SettingsRowText('Search place')),
  latitude(
    SettingsRowText(
      'Latitude',
      subtitle:
          'Decimal degrees or DMS (44 3 29 N). Positive is North, negative is South',
    ),
  ),
  longitude(
    SettingsRowText(
      'Longitude',
      subtitle:
          'Decimal degrees or DMS (121 18 55 W). Positive is East, negative is West',
    ),
  ),
  elevation(SettingsRowText('Elevation', subtitle: 'Height above sea level')),
  newSitePrompt(
    SettingsRowText(
      'Ask about a new site beyond',
      subtitle:
          'When the mount or this computer puts the rig this far from the stored site, offer once to update the site, review the horizon, change the output folder and mark polar alignment and guide calibration as stale. 0 is off.',
    ),
  ),
  syncServer(
    SettingsRowText(
      'Sync from server',
      subtitle: 'Fetch location from the connected imaging host',
    ),
  ),
  turnWiFiPrecise(
    SettingsRowText(
      'Turn Wi-Fi on for a precise fix',
      subtitle:
          'Wi-Fi is switched off, so the precise scan was skipped. Skotiq will switch it on, scan for nearby networks, and switch it back off.',
    ),
  ),
  advanced(SettingsRowText('Advanced')),
  googleGeolocationApiKey(
    SettingsRowText(
      'Google Geolocation API key',
      subtitle:
          'Optional. beaconDB, the key-free service Detect location uses, is mapped by volunteers and has no coverage in plenty of places; with a key from Google Cloud’s Geolocation API the same list of nearby networks goes to a far larger map first. The key is stored on this machine and sent only to Google.',
    ),
  ),
  observingEnvironment(SettingsRowText('Observing environment')),
  bortleClass(SettingsRowText('Bortle class')),
  limitingMagnitude(SettingsRowText('Limiting magnitude')),
  localHorizonMask(SettingsRowText('Local horizon mask')),
  time(SettingsRowText('Time')),
  timezone(SettingsRowText('Timezone')),
  useSystemTime(
    SettingsRowText(
      'Use system time',
      subtitle: 'Sync time from operating system',
    ),
  ),
  learnedObstructions(SettingsRowText('Learned obstructions'));

  const LocationRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `files-storage` Settings section.
enum FilesStorageRows with SettingsRowEntry {
  filesStorage(SettingsRowText('Files & storage')),
  filePaths(SettingsRowText('File paths')),
  storage(SettingsRowText('Storage')),
  applicationData(SettingsRowText('Application data')),
  databaseLogs(SettingsRowText('Database and logs')),
  backups(SettingsRowText('Backups')),
  selectBackupFolder(SettingsRowText('Select backup folder')),
  automaticBackups(SettingsRowText('Automatic backups')),
  sequenceAutoSave(SettingsRowText('Sequence auto-save')),
  enableSequenceAutoSave(
    SettingsRowText(
      'Enable sequence auto-save',
      subtitle: 'Persist local sequence edits in the background',
    ),
  ),
  sequenceSaveInterval(
    SettingsRowText(
      'Sequence save interval',
      subtitle: 'How often to save pending sequence edits',
    ),
  ),
  enableAutomaticBackups(
    SettingsRowText(
      'Enable automatic backups',
      subtitle: 'Periodically create full database backups',
    ),
  ),
  backupInterval(
    SettingsRowText(
      'Backup interval',
      subtitle: 'How often to create backups (hours)',
    ),
  ),
  maximumBackups(
    SettingsRowText(
      'Maximum backups',
      subtitle: 'Number of auto-save backups to retain',
    ),
  ),
  status(SettingsRowText('Status')),
  lastBackup(SettingsRowText('Last backup')),
  lastError(SettingsRowText.status('Last error')),
  enableAutomaticBackupsImagingComputer(
    SettingsRowText(
      'Enable automatic backups',
      subtitle: 'The imaging computer backs up its database on a schedule',
    ),
  ),
  keptImagingComputer(SettingsRowText.status('Kept by the imaging computer'));

  const FilesStorageRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `help` Settings section.
enum HelpRows with SettingsRowEntry {
  helpTutorials(SettingsRowText('Help & tutorials')),
  guidedFlows(SettingsRowText('Guided flows')),
  firstNightWalkthrough(
    SettingsRowText(
      'First night walkthrough',
      subtitle:
          '7-step guided wizard for your first imaging session. Connect, polar align, focus, frame, guide, sequence.',
    ),
  ),
  captureFirstLight(
    SettingsRowText(
      'Capture your first light',
      subtitle:
          'Run the one-click first-light flow again. Short exposure, auto-stretch, plate-solve, and label the field. Make sure a camera is connected first.',
    ),
  ),
  reRunEquipmentSetup(
    SettingsRowText(
      'Re-run equipment setup',
      subtitle:
          'Walk back through the equipment onboarding wizard to scan for gear, pick devices, and rebuild a profile from scratch.',
    ),
  ),
  reRunOnboardingTour(
    SettingsRowText(
      'Re-run onboarding tour',
      subtitle:
          'Replay the first-launch spotlight tour that highlights where Equipment, the Sequencer, Plan and plate solving live in the app.',
    ),
  ),
  generateDiagnosticDump(
    SettingsRowText(
      'Generate diagnostic dump',
      subtitle:
          'Package logs, settings, profile metadata, and system details for support.',
    ),
  ),
  tutorialTours(SettingsRowText('Tutorial tours')),
  resetProgress(SettingsRowText('Reset progress')),
  resetAllProgress(
    SettingsRowText(
      'Reset all progress',
      subtitle: 'Clear all tutorial progress and start fresh',
    ),
  );

  const HelpRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `updates` Settings section.
enum UpdatesRows with SettingsRowEntry {
  updates(SettingsRowText('Updates')),
  softwareUpdate(SettingsRowText('Software update'));

  const UpdatesRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `about` Settings section.
enum AboutRows with SettingsRowEntry {
  about(SettingsRowText('About')),
  systemInformation(SettingsRowText('System information')),
  license(SettingsRowText('License'));

  const AboutRows(this.text);

  @override
  final SettingsRowText text;
}
