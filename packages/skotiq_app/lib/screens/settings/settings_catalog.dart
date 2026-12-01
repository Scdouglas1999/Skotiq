import 'package:flutter/material.dart';

import '../../localization/skotiq_localizations.dart';
import 'catalog_settings_screen.dart';
import 'delivery_settings.dart';
import '../equipment/widgets/profiles_manager.dart';
import 'settings_search_index.g.dart';
import '../../router/settings_sections.dart';
import 'integrations_settings.dart';
import 'backup_screen.dart';
import 'merged_sections.dart';
import 'widgets/adaptive_conditions_settings.dart';
import 'widgets/adaptive_exposure_settings.dart';
import 'widgets/about_settings.dart';
import 'widgets/captured_images_settings.dart';
import 'widgets/rig_catalog_settings.dart';
import 'widgets/settings_widgets.dart' show SettingsFormScope;
import 'widgets/update_settings.dart';
import 'widgets/annotation_settings.dart';
import 'widgets/appearance_settings.dart';
import 'widgets/calibration_redirect.dart';
import 'widgets/connection_settings.dart';
import 'widgets/darkroom_autopilot_settings.dart';
import 'widgets/end_of_night_calibration_settings.dart';
import 'widgets/general_settings.dart';
import 'widgets/help_tutorials_settings.dart';
import 'widgets/image_grading_settings.dart';
import 'widgets/imaging_settings.dart';
import 'widgets/location_settings.dart';
import 'widgets/log_viewer.dart';
import 'widgets/notification_settings.dart';
import 'widgets/observation_log_settings.dart';
import 'widgets/observing_lists_settings.dart';
import 'widgets/phd2_guiding_settings.dart';
import 'plate_solving_settings_screen.dart';
import 'widgets/preflight_settings.dart';
import 'widgets/remote_access_settings.dart';
import 'widgets/replay_debug_settings.dart';
import 'widgets/science_settings.dart';
import 'widgets/sequencer_settings.dart';
import 'widgets/weather_safety_settings.dart';

export '../../router/settings_sections.dart';

/// One Settings section as the screen shows it: its identity plus the label
/// in the current language, its icon, its search synonyms and its page.
class SettingsSectionDef {
  final SettingsSectionId id;

  /// Display label in the current language.
  final String label;

  IconData get icon => id.icon;

  /// Hand-written synonyms: terms a user might type that appear nowhere in the
  /// section's own text ('dark mode' for Appearance, 'ASCOM' for a page headed
  /// 'Drivers', 'capture folder' for a row titled 'Image output').
  ///
  /// The rendered row titles are not listed here; they come from
  /// [kSettingsSearchTerms], which is generated from the section widgets.
  /// Kept small and deliberate: a synonym that is too generous makes the
  /// search match everything.
  final List<String> keywords;

  /// Builds the detail pane. The form factor comes from the enclosing
  /// [SettingsFormScope].
  final WidgetBuilder build;

  /// The screen this entry takes you to when its settings live there (for
  /// example 'Darkroom'); null for a section that is a Settings page. The
  /// navigation marks such an entry so it does not read as a page of its own.
  final String? opensIn;

  const SettingsSectionDef({
    required this.id,
    required this.label,
    required this.build,
    this.keywords = const [],
    this.opensIn,
  });

  /// The stable deep-link key, e.g. `'location'`.
  String get key => id.key;

  /// True if [query] (already lower-cased) matches this section's title, one
  /// of its synonyms, or the title of any row it renders.
  bool matches(String query) {
    if (label.toLowerCase().contains(query)) return true;
    for (final keyword in keywords) {
      if (keyword.toLowerCase().contains(query)) return true;
    }
    for (final term in kSettingsSearchTerms[key] ?? const <String>[]) {
      if (term.toLowerCase().contains(query)) return true;
    }
    return false;
  }
}

/// A group of [SettingsSectionDef]s in the sidebar.
class SettingsGroupDef {
  final SettingsGroupId id;

  /// What the user reads, in the current language.
  final String displayTitle;

  IconData get icon => id.icon;
  final List<SettingsSectionDef> sections;

  const SettingsGroupDef({
    required this.id,
    required this.displayTitle,
    required this.sections,
  });

  /// English name; an identifier, not for display.
  String get title => id.title;
}

/// The Settings catalog in the current language.
///
/// Structure (which sections exist, their groups and order) comes from
/// [SettingsSectionId] alone. This only attaches what the screen shows for
/// each one, and the `switch` in [_sectionDef] is exhaustive, so a section
/// cannot be declared without a page or shown without being declared.
List<SettingsGroupDef> buildSettingsGroups(BuildContext context) {
  final l10n = context.l10n;
  String t(String key) => l10n.text(key);

  return [
    for (final group in SettingsGroupId.values)
      SettingsGroupDef(
        id: group,
        displayTitle: t(group.titleKey),
        sections: [
          for (final id in group.sections) _sectionDef(id, t),
        ],
      ),
  ];
}

SettingsSectionDef _sectionDef(
  SettingsSectionId id,
  String Function(String key) t,
) {
  SettingsSectionDef page({
    List<String> keywords = const [],
    required WidgetBuilder build,
    String? opensIn,
  }) =>
      SettingsSectionDef(
        id: id,
        label: id.label(t),
        keywords: keywords,
        build: build,
        opensIn: opensIn,
      );

  return switch (id) {
    SettingsSectionId.general => page(
        keywords: const [
          'language',
          'units',
          'startup',
          'defaults',
          'time format',
        ],
        build: (context) => const GeneralSettings(),
      ),
    SettingsSectionId.appearance => page(
        keywords: const [
          'theme',
          'dark mode',
          'light mode',
          'colors',
          'sidebar',
          'font',
        ],
        build: (context) => const AppearanceSettings(),
      ),
    SettingsSectionId.location => page(
        keywords: const [
          'latitude',
          'longitude',
          'elevation',
          'horizon',
          'timezone',
          'observing site',
          'coordinates',
        ],
        build: (context) => const LocationSettingsPage(),
      ),
    SettingsSectionId.filesStorage => page(
        keywords: const [
          'file paths',
          'image output',
          'directory',
          'folder',
          'auto-save',
          'autosave',
          'backups',
          'storage',
          'save interval',

          // The Dashboard says "capture directory" and the status bar "save
          // path" for the row this page titles "Image output".
          'capture folder',
          'capture directory',
          'save path',
          'image folder',
          'disk space',
          'free space',
          'storage location',
        ],
        build: (context) => const FilesAndStorageSettings(),
      ),
    SettingsSectionId.help => page(
        keywords: const [
          'tutorials',
          'tours',
          'guides',
          'walkthrough',
          'onboarding',
        ],
        build: (context) => const HelpTutorialsSettings(),
      ),
    SettingsSectionId.about => page(
        keywords: const [
          'version',
          'license',
          'credits',
          'updates',
          'build',
        ],
        build: (context) => const AboutSettings(),
      ),
    SettingsSectionId.connection => page(
        keywords: const [
          'ascom',
          'alpaca',
          'indi',
          'devices',
          'driver',
          'network',
          'host',
          'port',
        ],
        build: (context) => const ConnectionSettings(),
      ),
    SettingsSectionId.equipmentProfiles => page(
        keywords: const [
          'camera',
          'mount',
          'focuser',
          'filter wheel',
          'guider',
          'gear',
          'rig',
        ],
        build: (context) => const ProfilesManager(),
      ),
    SettingsSectionId.phd2Guiding => page(
        keywords: const [
          'phd2',
          'guiding',
          'dithering',
          'calibration',
          'rms',
          'star lost',
        ],
        build: (context) => const Phd2GuidingSettings(),
      ),
    SettingsSectionId.plateSolving => page(
        keywords: const [
          'astap',
          'astrometry',
          'blind solve',
          'catalog',
          'sync',
          'center',
          'wcs',
        ],
        build: (context) => const PlateSolvingSettings(),
      ),
    SettingsSectionId.autofocus => page(
        keywords: const [
          'focus',
          'hfr',
          'curve',
          'v-curve',
          'temperature compensation',
          'predictive',
          'focus model',
          'slope',
          'per-filter',
          'backlash',
        ],
        build: (context) => const AutofocusMergedSettings(),
      ),
    SettingsSectionId.calibration => page(
        keywords: const [
          'flats',
          'darks',
          'bias',
          'master frames',
          'calibration',
          'dark library',
          'calibration library',
          'auto-calibrate',
          'temperature tolerance',
          'defect map',
        ],
        build: (context) => const CalibrationSettingsRedirect(),
        opensIn: 'Darkroom',
      ),
    SettingsSectionId.imaging => page(
        keywords: const [
          'exposure',
          'gain',
          'offset',
          'binning',
          'file format',
          'fits',
          'frame naming',
        ],
        build: (context) => const ImagingSettings(),
      ),
    SettingsSectionId.adaptiveExposure => page(
        keywords: const [
          'auto exposure',
          'sky background',
          'sub length',
          'optimization',
          'sky brightness',
        ],
        build: (context) => const AdaptiveExposureSettings(),
      ),
    SettingsSectionId.imageGrading => page(
        keywords: const [
          'hfr',
          'eccentricity',
          'star count',
          'reject',
          'quality',
          'grading thresholds',
        ],
        build: (context) => const ImageGradingSettings(),
      ),
    SettingsSectionId.annotations => page(
        keywords: const [
          'labels',
          'overlay',
          'dso',
          'stars',
          'grid',
          'constellation',
        ],
        build: (context) => const AnnotationSettingsPage(),
      ),
    SettingsSectionId.catalogs => page(
        keywords: const [
          'messier',
          'ngc',
          'ic',
          'star catalog',
          'database',
          'download',
        ],
        build: (context) => const CatalogSettingsScreen(),
      ),
    SettingsSectionId.sequencer => page(
        keywords: const [
          'sequence',
          'automation',
          'triggers',
          'meridian flip',
          'recovery',
          'behavior tree',
        ],
        build: (context) => const SequencerSettings(),
      ),
    SettingsSectionId.preflight => page(
        keywords: const [
          'preflight',
          'checklist',
          'readiness',
          'startup checks',
          'safety',
        ],
        build: (context) => const PreflightSettings(),
      ),
    SettingsSectionId.weatherSafety => page(
        keywords: const [
          'clouds',
          'rain',
          'wind',
          'safety monitor',
          'humidity',
          'roof',
          'abort',
        ],
        build: (context) => const WeatherSafetySettings(),
      ),
    SettingsSectionId.adaptiveConditions => page(
        keywords: const [
          'seeing',
          'transparency',
          'conditions',
          'adaptive',
          'sky quality',
        ],
        build: (context) => const AdaptiveConditionsSettings(),
      ),
    SettingsSectionId.endOfNightCalibration => page(
        keywords: const [
          'darks',
          'bias',
          'calibration',
          'dark library',
          'master dark',
          'end of night',
          'dawn',
          'cap',
          'warm up',
          'unattended',
        ],
        build: (context) => const EndOfNightCalibrationSettings(),
      ),
    SettingsSectionId.darkroom => page(
        keywords: const [
          'darkroom',
          'autopilot',
          'auto-integrate',
          'auto integrate',
          'post-session',
          'masters',
          'build masters',
          'dawn',
          'morning message',
          'delivery',
          'night end',
          'unattended',
        ],
        build: (context) => const DarkroomAutopilotSettings(),
        opensIn: 'Darkroom',
      ),
    SettingsSectionId.delivery => page(
        keywords: const [
          'delivery',
          'destination',
          'watched folder',
          'sftp',
          'nas',
          'copy',
          'artifacts',
          'masters',
          'peer',
          'pull',
        ],
        build: (context) => const DeliverySettings(),
      ),
    SettingsSectionId.science => page(
        keywords: const [
          'photometry',
          'astrometry',
          'measurements',
          'aavso',
          'variable stars',
          'science frames',
        ],
        build: (context) => const ScienceSettingsPage(),
      ),
    SettingsSectionId.observationLog => page(
        keywords: const [
          'log',
          'journal',
          'session notes',
          'records',
          'history',
        ],
        build: (context) => const ObservationLogSettings(),
      ),
    SettingsSectionId.observingLists => page(
        keywords: const [
          'target list',
          'wishlist',
          'plan',
          'import',
          'export',
        ],
        build: (context) => const ObservingListsSettings(),
      ),
    SettingsSectionId.notifications => page(
        keywords: const [
          'alerts',
          'push',
          'pushover',
          'discord',
          'routing',
          'channels',
          'per-category',
          'email',
        ],
        // NotificationSettings already embeds the per-event routing matrix
        // (NotificationRoutingSettings), so the `notification-routing` alias
        // resolves here and the page surfaces both — no second stack needed.
        build: (context) => const NotificationSettings(),
      ),
    SettingsSectionId.integrations => page(
        keywords: const [
          'plugins',
          'discord',
          'pushover',
          'home assistant',
          'webhook',
          'third-party',
        ],
        build: (context) => const IntegrationsSettings(),
      ),
    SettingsSectionId.remoteAccess => page(
        keywords: const [
          'remote control',
          'imaging computer',
          'link',
          'connect',
          'use this computer',
          'pairing',
          'pair',
          'paired devices',
          'phone',
          'tablet',
          'discovery',
          'mobile',
          'web',
          'encryption',
          'companion',
        ],
        build: (context) => const RemoteAccessSettings(),
      ),
    SettingsSectionId.logs => page(
        keywords: const [
          'log viewer',
          'diagnostics',
          'debug log',
          'errors',
          'verbosity',
        ],
        build: (context) => const LogViewer(),
      ),
    SettingsSectionId.backup => page(
        keywords: const [
          'backup',
          'restore',
          'export',
          'import',
          'snapshot',
          'database',
          'migrate',
        ],
        build: (context) => const BackupScreen(),
      ),
    SettingsSectionId.updates => page(
        keywords: const [
          'update',
          'ota',
          'upgrade',
          'firmware',
          'version',
          'rollback',
          'appliance',
        ],
        build: (context) => const UpdateSettings(),
      ),
    SettingsSectionId.rigCatalogs => page(
        keywords: const [
          'catalog',
          'plate solve',
          'star catalog',
          'astrometry',
          'download catalog',
          'appliance',
          'rig',
        ],
        build: (context) => const RigCatalogSettings(),
      ),
    SettingsSectionId.capturedImages => page(
        keywords: const [
          'gallery',
          'images',
          'frames',
          'captures',
          'thumbnails',
          'photos',
          'appliance',
        ],
        build: (context) => const CapturedImagesSettings(),
      ),
    SettingsSectionId.replayDebug => page(
        keywords: const [
          'replay',
          'debug',
          'session replay',
          'recording',
          'developer',
          'demo rig',
          'testing',
        ],
        build: (context) => const ReplayDebugSettings(),
      ),
  };
}
