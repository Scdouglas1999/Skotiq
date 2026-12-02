// The Notifications & Remote group of the settings row catalog.
part of '../settings_rows.dart';

/// The searchable texts of the `notifications` Settings section.
enum NotificationsRows with SettingsRowEntry {
  notifications(SettingsRowText('Notifications')),
  skotiqSOwnAlerts(SettingsRowText("Skotiq's own alerts")),
  sendTheseAlerts(
    SettingsRowText(
      'Send these alerts',
      subtitle:
          'The end of the night, errors and meridian flips, below. Off sends none of them. Run events further down are not affected.',
    ),
  ),
  sound(
    SettingsRowText(
      'Sound',
      subtitle: 'Play a short sound in the app with each of them.',
    ),
  ),
  endNight(SettingsRowText('End of the night')),
  errors(SettingsRowText('Errors')),
  meridianFlip(SettingsRowText('Meridian flip')),
  criticalProblemsDuringRun(SettingsRowText('Critical problems during a run')),
  ringComputer(
    SettingsRowText(
      'Ring on this computer',
      subtitle:
          'Sound an alarm here when a run hits a critical problem, such as a mount fault or a failed recovery.',
    ),
  ),
  alarmSound(SettingsRowText('Alarm sound', subtitle: 'What rings.')),
  sendPairedPhones(SettingsRowText('Send to paired phones')),
  pushPhones(SettingsRowText('Push to phones')),
  setImagingComputer(
    SettingsRowText(
      'Set on the imaging computer',
      subtitle:
          'Which events reach phones is set on the computer that runs the rig.',
    ),
  ),
  loading(
    SettingsRowText.status(
      'Loading',
      subtitle: 'The phone settings appear once they have loaded.',
    ),
  ),
  couldNotLoadPhone(
    SettingsRowText.status('Could not load the phone settings'),
  ),
  sharedEveryPhone(
    SettingsRowText(
      'Shared by every phone',
      subtitle:
          'These settings apply to every phone linked to the imaging computer.',
    ),
  ),
  sequenceCompleted(
    SettingsRowText('Sequence completed', subtitle: 'When a run finishes.'),
  ),
  sequenceFailed(
    SettingsRowText(
      'Sequence failed',
      subtitle: 'When a run fails or is stopped.',
    ),
  ),
  meridianFlipWhenMount(
    SettingsRowText('Meridian flip', subtitle: 'When the mount flips.'),
  ),
  weatherUnsafe(
    SettingsRowText(
      'Weather unsafe',
      subtitle: 'When the weather turns unsafe.',
    ),
  ),
  guidingLost(
    SettingsRowText(
      'Guiding lost',
      subtitle: 'When the guide star stays lost.',
    ),
  ),
  exposureFailed(
    SettingsRowText('Exposure failed', subtitle: 'When an exposure fails.'),
  ),
  autofocusFailed(
    SettingsRowText('Autofocus failed', subtitle: 'When autofocus fails.'),
  ),
  equipmentDisconnected(
    SettingsRowText('Equipment disconnected', subtitle: 'When a device drops.'),
  ),
  sendTest(
    SettingsRowText(
      'Send a test',
      subtitle:
          'Sends a test to paired phones. If it does not arrive, the log says why.',
    ),
  ),
  setUpImagingComputer(
    SettingsRowText(
      'Set up on the imaging computer',
      subtitle:
          'Email, webhook, Telegram, Discord and Pushover, and which events go to each, are set here once this app is linked to the imaging computer. The MQTT broker is under Home Assistant below.',
    ),
  ),
  emailWebhookTelegramDiscord(
    SettingsRowText(
      'Email, webhook, Telegram, Discord and Pushover',
      subtitle:
          'Where the imaging computer sends alerts, and which events go to each.',
    ),
  ),
  couldNotReadImaging(
    SettingsRowText.status(
      'Could not read the imaging computer',
      subtitle: 'Its alert settings show here once it answers.',
    ),
  ),
  readingImagingComputer(
    SettingsRowText.status('Reading the imaging computer…'),
  ),
  whereAlertsGo(SettingsRowText('Where alerts go')),
  sendAlerts(
    SettingsRowText(
      'Send alerts',
      subtitle:
          'Off, no alert goes anywhere: not to the app, phones, email or chat. Each event below says where it goes.',
    ),
  ),
  events(SettingsRowText('Events')),
  offNotSentAnywhere(SettingsRowText('Off, it is not sent anywhere.')),
  couldNotLoadConfiguration(
    SettingsRowText.status('Could not load configuration'),
  ),
  emailSmtp(SettingsRowText('Email (SMTP)')),
  password(
    SettingsRowText('Password', subtitle: 'Stored securely in the OS keyring.'),
  ),
  useStarttls(
    SettingsRowText('Use STARTTLS', subtitle: 'Recommended for ports 25/587'),
  ),
  saveSmtpSettings(SettingsRowText('Save SMTP settings')),
  testEmail(
    SettingsRowText(
      'Test email',
      subtitle: 'Send a test email through the configured SMTP server',
    ),
  ),
  genericWebhook(SettingsRowText('Generic webhook')),
  url(
    SettingsRowText('URL', subtitle: 'POST target (Home Assistant, n8n, etc.)'),
  ),
  bodyTemplate(SettingsRowText('Body template')),
  headers(
    SettingsRowText('Headers', subtitle: 'One per line, format: Name: value'),
  ),
  saveWebhookConfig(SettingsRowText('Save webhook config')),
  testWebhook(SettingsRowText('Test webhook')),
  pushover(SettingsRowText('Pushover')),
  apiToken(SettingsRowText('API token')),
  userKey(SettingsRowText('User key')),
  savePushoverConfig(SettingsRowText('Save Pushover config')),
  testPushover(SettingsRowText('Test Pushover')),
  telegram(SettingsRowText('Telegram')),
  botToken(SettingsRowText('Bot token')),
  chatId(SettingsRowText('Chat ID')),
  silentNotification(SettingsRowText('Silent notification')),
  saveTelegramConfig(SettingsRowText('Save Telegram config')),
  testTelegram(SettingsRowText('Test Telegram')),
  discord(SettingsRowText('Discord')),
  webhookUrl(
    SettingsRowText(
      'Webhook URL',
      subtitle:
          'The URL itself authenticates the request, so it is stored securely.',
    ),
  ),
  usernameOverride(SettingsRowText('Username override')),
  saveDiscordConfig(SettingsRowText('Save Discord config')),
  testDiscord(SettingsRowText('Test Discord')),
  mqttBroker(SettingsRowText('MQTT broker')),
  passwordOptional(SettingsRowText('Password (optional)')),
  useTls(SettingsRowText('Use TLS')),
  qos(SettingsRowText('QoS')),
  retain(SettingsRowText('Retain')),
  saveMqttConfig(SettingsRowText('Save MQTT config')),
  testMqttPublish(SettingsRowText('Test MQTT publish')),
  homeAssistant(SettingsRowText('Home Assistant')),
  publishHomeAssistant(SettingsRowText('Publish to Home Assistant')),
  deviceName(
    SettingsRowText(
      'Device name',
      subtitle: 'Blank = "Skotiq Observatory <profile>"',
    ),
  ),
  allowControlHomeAssistant(
    SettingsRowText(
      'Allow control from Home Assistant',
      subtitle:
          'Lets HA pause/resume and abort the running sequence. Off = read-only sensors.',
    ),
  ),
  saveHomeAssistantConfig(SettingsRowText('Save Home Assistant config')),
  homeAssistantImagingHost(SettingsRowText('Home Assistant (imaging host)')),
  publishHomeAssistantUsesImaging(
    SettingsRowText(
      'Publish to Home Assistant',
      subtitle: "Uses the imaging host's MQTT broker and its password.",
    ),
  ),
  loadingHostConfiguration(
    SettingsRowText.status('Loading host configuration…'),
  ),
  hostConfigurationUnavailable(
    SettingsRowText.status(
      'Host configuration unavailable',
      subtitle: 'Reconnect to the imaging host and try again.',
    ),
  ),
  runsImagingHost(
    SettingsRowText(
      'Runs on the imaging host',
      subtitle:
          'This broker is separate from notification MQTT on this phone and remains active after the phone disconnects.',
    ),
  ),
  publishHomeAssistantAutoDiscover(
    SettingsRowText(
      'Publish to Home Assistant',
      subtitle: 'Auto-discover this observatory over host-side MQTT',
    ),
  ),
  deviceNameBlankSkotiq(
    SettingsRowText(
      'Device name',
      subtitle: 'Blank = Skotiq Observatory and active profile',
    ),
  ),
  allowControlHomeAssistantPermitPause(
    SettingsRowText(
      'Allow control from Home Assistant',
      subtitle: 'Permit pause, resume, and abort commands',
    ),
  ),
  hostMqttBroker(SettingsRowText('Host MQTT broker')),
  brokerPort(SettingsRowText('Broker port')),
  brokerUsername(SettingsRowText('Broker username')),
  brokerPassword(
    SettingsRowText(
      'Broker password',
      subtitle: 'Write-only secret stored on the imaging host.',
    ),
  ),
  stateTopic(SettingsRowText('State topic')),
  mqttClientId(SettingsRowText('MQTT client ID')),
  discoveryPrefix(SettingsRowText('Discovery prefix')),
  send(SettingsRowText('SEND TO')),
  mostPerHour(SettingsRowText('At most per hour')),
  wait(SettingsRowText('Wait'));

  const NotificationsRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `integrations` Settings section.
enum IntegrationsRows with SettingsRowEntry {
  integrations(SettingsRowText('Integrations')),
  discordPushoverHomeAssistant(
    SettingsRowText(
      'Discord, Pushover and Home Assistant',
      subtitle:
          'Set on the Notifications page, which saves them on the imaging computer.',
    ),
  ),
  imagingHost(SettingsRowText('Imaging host')),
  managedImagingHost(
    SettingsRowText(
      'Managed on the imaging host',
      subtitle:
          'The plugins of the imaging computer show here once this app is linked to it.',
    ),
  ),
  pluginsImagingComputer(SettingsRowText('Plugins on the imaging computer')),
  turningPluginsOff(SettingsRowText('Turning plugins on or off')),
  readingImagingComputer(
    SettingsRowText.status('Reading the imaging computer…'),
  ),
  sendRunEventsDiscord(
    SettingsRowText(
      'Send run events to Discord, Pushover or email',
      subtitle: 'Which events go where is set on the Notifications page.',
    ),
  ),
  notificationsEvents(SettingsRowText('Notifications & events')),
  plugins(SettingsRowText('Plugins')),
  noPlugins(
    SettingsRowText.status(
      'No plugins',
      subtitle: 'The imaging computer has no plugins built in.',
    ),
  ),
  couldNotReadPlugins(SettingsRowText.status('Could not read the plugins')),
  readingPlugins(SettingsRowText.status('Reading the plugins…')),
  baseUrl(SettingsRowText('Base URL')),
  longLivedAccessToken(SettingsRowText('Long-lived access token')),
  defaultTestWebhookUrl(SettingsRowText('Default / test webhook URL'));

  const IntegrationsRows(this.text);

  @override
  final SettingsRowText text;
}

/// The searchable texts of the `remote-access` Settings section.
enum RemoteAccessRows with SettingsRowEntry {
  openDashboard(SettingsRowText('Open the dashboard')),
  whoCanConnect(SettingsRowText('Who can connect')),
  pageTitle(SettingsRowText.translated('remoteAccessTitle')),
  webServer(SettingsRowText.translated('remoteAccessWebServer')),
  enableTitle(
    SettingsRowText.translated(
      'remoteAccessEnableTitle',
      subtitle: 'remoteAccessEnableDesc',
    ),
  ),
  portTitle(
    SettingsRowText.translated(
      'remoteAccessPortTitle',
      subtitle: 'remoteAccessPortDesc',
    ),
  ),
  hostActiveTitle(
    SettingsRowText.translated(
      'remoteAccessHostActiveTitle',
      subtitle: 'remoteAccessHostActiveBody',
    ),
  ),
  localActionTitle(SettingsRowText.translated('remoteAccessLocalActionTitle')),
  lanActionTitle(SettingsRowText.translated('remoteAccessLanActionTitle')),
  detailsTitle(SettingsRowText.translated('remoteAccessDetailsTitle')),
  pairDevice(SettingsRowText('Pair a device')),
  pairPhoneTabletBrowser(
    SettingsRowText(
      'Pair a phone, tablet or browser',
      subtitle: 'pairingStartDesc',
      subtitleIsKey: true,
    ),
  ),
  fingerprint(
    SettingsRowText(
      'remoteAccessFingerprint',
      subtitle:
          'The phone shows it too. Check that they match before you connect.',
      titleIsKey: true,
    ),
  ),
  pairingDevicesTitle(SettingsRowText.translated('pairingDevicesTitle')),
  pairingRenameLabel(SettingsRowText.translated('pairingRenameLabel'));

  const RemoteAccessRows(this.text);

  @override
  final SettingsRowText text;
}
