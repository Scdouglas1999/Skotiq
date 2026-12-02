/// The texts every Settings page shows and the Settings search finds: row
/// titles and descriptions, section and page headings, and input labels.
///
/// The settings pages render these values and
/// `tools/production/settings_search_index_gen.dart` builds the search index
/// from them, so a row cannot read one way on screen and another in search.
/// The generator runs under plain Dart, so this library imports nothing.
library;

part 'settings_rows/general_rows.dart';
part 'settings_rows/equipment_rows.dart';
part 'settings_rows/imaging_rows.dart';
part 'settings_rows/automation_safety_rows.dart';
part 'settings_rows/science_rows.dart';
part 'settings_rows/notifications_remote_rows.dart';
part 'settings_rows/advanced_rows.dart';

/// One text a Settings page shows: a row's title and its description, a
/// heading, or an input's label.
final class SettingsRowText {
  const SettingsRowText(
    this.title, {
    this.subtitle,
    this.titleIsKey = false,
    this.subtitleIsKey = false,
    this.phoneOnly = false,
  }) : searchable = true;

  /// [title] and [subtitle] are translation keys.
  const SettingsRowText.translated(
    this.title, {
    this.subtitle,
    this.phoneOnly = false,
  }) : titleIsKey = true,
       subtitleIsKey = subtitle != null,
       searchable = true;

  /// A page's own state rather than a setting: loading, a failure to read, an
  /// empty list. The page shows it; the search does not offer it.
  const SettingsRowText.status(this.title, {this.subtitle})
    : titleIsKey = false,
      subtitleIsKey = false,
      searchable = false,
      phoneOnly = false;

  /// The text in English, or its translation key when [titleIsKey].
  final String title;

  /// The row's description, or its translation key when [subtitleIsKey].
  final String? subtitle;

  final bool titleIsKey;

  final bool subtitleIsKey;

  /// Whether the Settings search offers this text.
  final bool searchable;

  /// Shown only in the phone app, so only the phone's search offers it.
  final bool phoneOnly;
}

/// A named entry of one section's catalog enum.
mixin SettingsRowEntry {
  SettingsRowText get text;

  String get title => text.title;

  String? get subtitle => text.subtitle;

  bool get titleIsKey => text.titleIsKey;

  bool get subtitleIsKey => text.subtitleIsKey;

  bool get searchable => text.searchable;

  bool get phoneOnly => text.phoneOnly;
}

/// Settings section key -> the texts its page shows, in page order.
const Map<String, List<SettingsRowEntry>> kSettingsRowCatalog = {
  'general': GeneralRows.values,
  'appearance': AppearanceRows.values,
  'location': LocationRows.values,
  'files-storage': FilesStorageRows.values,
  'help': HelpRows.values,
  'updates': UpdatesRows.values,
  'about': AboutRows.values,
  'connection': ConnectionRows.values,
  'equipment-profiles': EquipmentProfilesRows.values,
  'phd2-guiding': Phd2GuidingRows.values,
  'plate-solving': PlateSolvingRows.values,
  'autofocus': AutofocusRows.values,
  'calibration': CalibrationRows.values,
  'imaging': ImagingRows.values,
  'adaptive-exposure': AdaptiveExposureRows.values,
  'image-grading': ImageGradingRows.values,
  'annotations': AnnotationsRows.values,
  'catalogs': CatalogsRows.values,
  'sequencer': SequencerRows.values,
  'preflight': PreflightRows.values,
  'weather-safety': WeatherSafetyRows.values,
  'adaptive-conditions': AdaptiveConditionsRows.values,
  'end-of-night-calibration': EndOfNightCalibrationRows.values,
  'darkroom': DarkroomRows.values,
  'delivery': DeliveryRows.values,
  'science': ScienceRows.values,
  'observation-log': ObservationLogRows.values,
  'observing-lists': ObservingListsRows.values,
  'notifications': NotificationsRows.values,
  'integrations': IntegrationsRows.values,
  'remote-access': RemoteAccessRows.values,
  'logs': LogsRows.values,
  'backup': BackupRows.values,
  'captured-images': CapturedImagesRows.values,
  'replay-debug': ReplayDebugRows.values,
};
