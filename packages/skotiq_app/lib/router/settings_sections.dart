import 'package:flutter/widgets.dart' show IconData;
import 'package:lucide_icons/lucide_icons.dart';

/// The sidebar groups of the Settings screen, in display order.
enum SettingsGroupId {
  general('General', 'settingsGroupGeneral', LucideIcons.settings),
  equipment('Equipment', 'settingsGroupEquipment', LucideIcons.boxes),
  imaging('Imaging', 'settingsGroupImaging', LucideIcons.camera),
  automationSafety('Automation & Safety', 'settingsGroupAutomationSafety',
      LucideIcons.listOrdered),
  science('Science', 'settingsGroupScience', LucideIcons.flaskConical),
  notificationsRemote('Notifications & Remote',
      'settingsGroupNotificationsRemote', LucideIcons.bell),
  advanced('Advanced', 'settingsGroupAdvanced', LucideIcons.bug);

  const SettingsGroupId(this.title, this.titleKey, this.icon);

  /// English name; an identifier, never shown translated.
  final String title;

  /// Localization key of the name the operator reads.
  final String titleKey;

  final IconData icon;

  /// This group's sections, in sidebar order.
  List<SettingsSectionId> get sections => [
        for (final section in SettingsSectionId.values)
          if (section.group == this) section,
      ];
}

/// On a linked client, where a Settings section's values are stored.
enum SettingsScope {
  /// On the imaging host, shared by everyone linked to it.
  imagingHost,

  /// On the device showing them: its look, its help and app version.
  thisDevice,

  /// Some groups on each: the section labels each of its groups itself.
  eachGroup,
}

/// Every Settings section. The declaration order within a group is the
/// sidebar order; this enum is the only place a section's key, group, icon,
/// name and position are written down.
///
/// [key] is the string that appears in `/settings?section=<key>` URLs, in
/// tour steps, and in routes carried by core models, so it never changes.
/// A section that is renamed or merged keeps resolving through [aliases].
enum SettingsSectionId {
  general(
    'general',
    SettingsGroupId.general,
    icon: LucideIcons.settings,
    titleKey: 'settingsGeneral',
  ),
  appearance(
    'appearance',
    SettingsGroupId.general,
    icon: LucideIcons.palette,
    titleKey: 'settingsAppearance',
    scope: SettingsScope.thisDevice,
  ),
  location(
    'location',
    SettingsGroupId.general,
    icon: LucideIcons.mapPin,
    titleKey: 'settingsLocation',
  ),
  filesStorage(
    'files-storage',
    SettingsGroupId.general,
    icon: LucideIcons.folder,
    titleKey: 'settingsFilesStorage',
  ),
  help(
    'help',
    SettingsGroupId.general,
    icon: LucideIcons.helpCircle,
    titleKey: 'settingsHelpTutorials',
    scope: SettingsScope.thisDevice,
  ),
  updates(
    'updates',
    SettingsGroupId.general,
    icon: LucideIcons.downloadCloud,
    title: 'Updates',
    scope: SettingsScope.eachGroup,
  ),
  about(
    'about',
    SettingsGroupId.general,
    icon: LucideIcons.info,
    titleKey: 'settingsAbout',
    scope: SettingsScope.thisDevice,
  ),

  connection(
    'connection',
    SettingsGroupId.equipment,
    icon: LucideIcons.wifi,
    titleKey: 'settingsConnection',
    scope: SettingsScope.eachGroup,
  ),
  equipmentProfiles(
    'equipment-profiles',
    SettingsGroupId.equipment,
    icon: LucideIcons.boxes,
    titleKey: 'settingsEquipmentProfiles',
  ),
  phd2Guiding(
    'phd2-guiding',
    SettingsGroupId.equipment,
    icon: LucideIcons.target,
    titleKey: 'settingsPhd2Guiding',
  ),
  plateSolving(
    'plate-solving',
    SettingsGroupId.equipment,
    icon: LucideIcons.crosshair,
    titleKey: 'settingsPlateSolving',
  ),
  autofocus(
    'autofocus',
    SettingsGroupId.equipment,
    icon: LucideIcons.focus,
    titleKey: 'settingsAutofocus',
  ),
  calibration(
    'calibration',
    SettingsGroupId.equipment,
    icon: LucideIcons.sliders,
    titleKey: 'settingsCalibration',
  ),

  imaging(
    'imaging',
    SettingsGroupId.imaging,
    icon: LucideIcons.camera,
    titleKey: 'settingsImaging',
  ),
  adaptiveExposure(
    'adaptive-exposure',
    SettingsGroupId.imaging,
    icon: LucideIcons.sun,
    titleKey: 'settingsAdaptiveExposure',
  ),
  imageGrading(
    'image-grading',
    SettingsGroupId.imaging,
    icon: LucideIcons.star,
    titleKey: 'settingsImageGrading',
  ),
  annotations(
    'annotations',
    SettingsGroupId.imaging,
    icon: LucideIcons.tag,
    titleKey: 'settingsAnnotations',
    scope: SettingsScope.thisDevice,
  ),
  catalogs(
    'catalogs',
    SettingsGroupId.imaging,
    icon: LucideIcons.database,
    titleKey: 'settingsCatalogs',
    scope: SettingsScope.eachGroup,
  ),

  sequencer(
    'sequencer',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.listOrdered,
    titleKey: 'settingsSequencer',
  ),
  preflight(
    'preflight',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.clipboardCheck,
    titleKey: 'settingsPreflight',
  ),
  weatherSafety(
    'weather-safety',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.cloudSun,
    titleKey: 'settingsWeatherSafety',
  ),
  adaptiveConditions(
    'adaptive-conditions',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.cloud,
    titleKey: 'settingsAdaptiveConditions',
  ),
  // The darks and bias the night's lights need; before the Darkroom entry
  // because its masters feed that pass.
  endOfNightCalibration(
    'end-of-night-calibration',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.moonStar,
    title: 'End-of-night calibration',
  ),
  // Points at the Darkroom's Activity tab, where night-end automation lives.
  darkroom(
    'darkroom',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.sparkles,
    title: 'Night-end automation',
  ),
  // The tail of the unattended night, so it sits with the rest of it rather
  // than under Advanced.
  delivery(
    'delivery',
    SettingsGroupId.automationSafety,
    icon: LucideIcons.send,
    title: 'Delivery',
  ),

  science(
    'science',
    SettingsGroupId.science,
    icon: LucideIcons.flaskConical,
    titleKey: 'settingsScience',
  ),
  observationLog(
    'observation-log',
    SettingsGroupId.science,
    icon: LucideIcons.bookOpen,
    titleKey: 'settingsObservationLog',
  ),
  observingLists(
    'observing-lists',
    SettingsGroupId.science,
    icon: LucideIcons.list,
    titleKey: 'settingsObservingLists',
  ),

  notifications(
    'notifications',
    SettingsGroupId.notificationsRemote,
    icon: LucideIcons.bell,
    titleKey: 'settingsNotifications',
  ),
  integrations(
    'integrations',
    SettingsGroupId.notificationsRemote,
    icon: LucideIcons.puzzle,
    titleKey: 'settingsIntegrations',
  ),
  remoteAccess(
    'remote-access',
    SettingsGroupId.notificationsRemote,
    icon: LucideIcons.globe,
    titleKey: 'settingsRemoteAccess',
  ),

  logs(
    'logs',
    SettingsGroupId.advanced,
    icon: LucideIcons.fileText,
    titleKey: 'settingsLogs',
  ),
  backup(
    'backup',
    SettingsGroupId.advanced,
    icon: LucideIcons.archive,
    title: 'Backup & restore',
  ),
  capturedImages(
    'captured-images',
    SettingsGroupId.advanced,
    icon: LucideIcons.image,
    title: 'Captured images',
  ),
  replayDebug(
    'replay-debug',
    SettingsGroupId.advanced,
    icon: LucideIcons.bug,
    titleKey: 'settingsReplayDebug',
  );

  const SettingsSectionId(
    this.key,
    this.group, {
    required this.icon,
    this.titleKey,
    this.title,
    this.scope = SettingsScope.imagingHost,
  }) : assert((titleKey == null) != (title == null));

  final String key;
  final SettingsGroupId group;

  final IconData icon;

  /// Localization key of the name the operator reads.
  final String? titleKey;

  /// The name of a section that has no translation yet.
  final String? title;

  /// The name the operator reads, through [translate] for a translated one.
  String label(String Function(String key) translate) =>
      titleKey != null ? translate(titleKey!) : title!;

  /// On a linked client, where the section's values are stored.
  final SettingsScope scope;

  /// The section a fresh Settings screen shows.
  static const SettingsSectionId first = SettingsSectionId.general;

  /// Old or alternative keys that must keep landing somewhere sensible: a
  /// section that was merged into another, a page that moved, and the keys
  /// older builds and docs wrote into links.
  static const Map<String, SettingsSectionId> aliases = {
    // Files & storage = file paths + auto-save.
    'file-paths': SettingsSectionId.filesStorage,
    'auto-save': SettingsSectionId.filesStorage,
    'storage': SettingsSectionId.filesStorage,
    // Autofocus = autofocus + predictive autofocus + focus model.
    'predictive-af': SettingsSectionId.autofocus,
    'focus-model': SettingsSectionId.autofocus,
    // Notifications = notifications + routing.
    'notification-routing': SettingsSectionId.notifications,
    // The calibration pages moved to the Darkroom; the Calibration entry
    // points there.
    'dark-library': SettingsSectionId.calibration,
    'calibration-library': SettingsSectionId.calibration,
    // Catalogs shows the imaging computer's catalogs beside this machine's.
    'rig-catalogs': SettingsSectionId.catalogs,
  };

  /// The section [key] names, directly or through [aliases]; null for null or
  /// an unknown key.
  static SettingsSectionId? resolve(String? key) {
    if (key == null) return null;
    for (final section in values) {
      if (section.key == key) return section;
    }
    return aliases[key];
  }
}
