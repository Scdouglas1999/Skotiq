// Row results that do not land in the catalog landing test today, by
// section, each with why. A text that starts landing must leave this list.
const Map<String, Set<String>> kKnownCatalogMisses = {
  // A folder picker title, a backup error, and a linked host's backup state.
  'files-storage': {
    // Merged section bands are not search targets.
    'File paths',
    'Select backup folder',
    'Last error',
    'Kept by the imaging computer',
  },
  // A card heading, not a row.
  'updates': {
    'Software update',
  },
  // Card headings, not rows.
  'about': {
    'System information',
    'License',
  },
  // Rows of a linked client with a reachable imaging computer.
  'connection': {
    'Server address',
    'Full control',
    'Work locally',
    'Remote features',
    'Refresh host settings',
  },
  // The profile editor dialog; the harness has no profile.
  'equipment-profiles': {
    'Profiles',
    'Profile identity',
    'Optical train',
    'Focal length (mm)',
    'Aperture (mm)',
    'Reducer or barlow factor',
    'stored in the profile',
    'Devices',
    'Camera defaults',
  },
  // Shown when no solver is found, and loading or failure states.
  'plate-solving': {
    'Install ASTAP',
    'Download a star catalog',
    'Click re-scan',
    'Loading…',
    'Reading saved solve parameters',
    'Failed to load solve parameters',
  },
  // Shown only with a filter wheel connected.
  'autofocus': {
    'Designated autofocus filter',
    // The desktop two-column rows are not search targets.
    'Use filter offsets',
    'Apply focus offsets when changing filters',
    'Initial offset steps',
    'Steps out from center for V-curve',
    'Autofocus method',
    'Curve fitting strategy',
    'Step size',
    'Focuser steps between measurement points',
    'Exposure time',
    'Default AF frame exposure',
    'Disable guiding during AF',
    'Stop autoguider while focusing',
    'Number of attempts',
    'Retry count on failure',
    'Use brightest n stars',
    'Outer crop ratio',
    'Inner crop ratio',
    'Binning',
    'R² threshold',
    'Minimum acceptable curve fit quality',
    'HFR tolerance on failure',
    'Focuser settle time',
    'Wait after focuser move',
    'Exposures per point',
    'Frames to average per focus position',
    'Backlash compensation',
    // Merged section bands are not search targets.
    'Predictive autofocus',
    'Focus model',
  },

  // A redirect card heading.
  'calibration': {
    'Calibration is in the Darkroom',
  },
  // Shown only when the archive format is XISF.
  'imaging': {
    'XISF compression',
    'XISF checksums',
  },
  // Shown only when the global default is on.
  'adaptive-exposure': {
    'Reference sky brightness',
    'Shortest exposure',
    'Adaptive exposure never goes below this',
    'Longest exposure',
    'Adaptive exposure never goes above this',
    'Per-filter overrides',
    'min s',
    'max s',
  },
  // Shown only when obstruction detection is on.
  'image-grading': {
    'When an obstruction is confirmed',
  },
  // Catalog card headings and confirmation dialogs, not rows.
  'catalogs': {
    'Delete catalogs',
    'Delete annotation catalog',
    'HYG star database',
    'OpenNGC',
    'Advanced',
    'Actions',
    'GLADE+ galaxy catalog',
    'Deep-Star Tier (Tycho-2 / Gaia)',
    'Minor Planets & Comets (MPC)',
    'Mirror address',
  },
  // Rows of the other meridian flip trigger methods.
  'sequencer': {
    'Minutes before limit',
    'Flip before mount reaches tracking limit',
    'Hour angle threshold',
    'Wait before flip',
  },
  // A redirect card heading.
  'darkroom': {
    'Night-end automation is in the Darkroom',
  },
  // The destination editor fields, and pulls by a paired desktop.
  'delivery': {
    'Paired desktop pulls',
    'Name',
    'Rig name in delivered files',
    'Folder',
    'Host',
    'Port',
    'User',
    'Remote directory',
    'Private key',
    'Peer id',
  },
  // An empty state.
  'observing-lists': {
    'No observing lists yet',
  },
  // Channel forms behind collapsed panels, linked host states and the phone's own settings.
  'notifications': {
    'Loading',
    'Could not load the phone settings',
    'Shared by every phone',
    'Email, webhook, Telegram, Discord and Pushover',
    'Could not read the imaging computer',
    'Reading the imaging computer…',
    'Password',
    'Use STARTTLS',
    'Recommended for ports 25/587',
    'Save SMTP settings',
    'Test email',
    'URL',
    'POST target (Home Assistant, n8n, etc.)',
    'Body template',
    'Headers',
    'One per line, format: Name: value',
    'Save webhook config',
    'Test webhook',
    'API token',
    'User key',
    'Save Pushover config',
    'Test Pushover',
    'Bot token',
    'Chat ID',
    'Silent notification',
    'Save Telegram config',
    'Test Telegram',
    'Webhook URL',
    'Username override',
    'Save Discord config',
    'Test Discord',
    'Password (optional)',
    'Use TLS',
    'QoS',
    'Retain',
    'Save MQTT config',
    'Test MQTT publish',
    'Home Assistant (imaging host)',
    'Loading host configuration…',
    'Host configuration unavailable',
    'Runs on the imaging host',
    'Permit pause, resume, and abort commands',
    'Host MQTT broker',
    'Broker port',
    'Broker username',
    'Broker password',
    'State topic',
    'MQTT client ID',
    'Discovery prefix',
    'SEND TO',
    'At most per hour',
    'Wait',
  },
  // Linked host plugin states and fields behind collapsed panels.
  'integrations': {
    'Plugins on the imaging computer',
    'Turning plugins on or off',
    'Reading the imaging computer…',
    'No plugins',
    'Could not read the plugins',
    'Reading the plugins…',
    'Base URL',
    'Long-lived access token',
    'Default / test webhook URL',
  },
  // Shown only while the web server runs.
  'remote-access': {
    'Open on this computer',
    'From another device on your network',
    'Connection details',
    'Fingerprint',
    'Device name',
  },
  // Export dialog choices.
  'logs': {
    'Entries on screen',
    'Full history',
  },
  // Card headings, not rows.
  'backup': {
    'Auto-save status',
    'Quick actions',
    'Recent backups',
    'Backup & sync',
    'Backup & Sync (imaging host)',
  },
  // The demo rig, a hidden test feature shown on the phone.
  'replay-debug': {
    'Testing',
    'Demo rig (testing)',
  },
};
