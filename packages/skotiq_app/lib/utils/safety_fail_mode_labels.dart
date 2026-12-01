import 'package:skotiq_core/models.dart';

/// The one naming of [SafetyFailMode] for Sequencer > Safety, Weather Safety
/// and the Weather screen.
extension SafetyFailModeLabels on SafetyFailMode {
  String get label => switch (this) {
        SafetyFailMode.failClosed => 'Fail Closed (Park)',
        SafetyFailMode.failOpen => 'Fail Open (Continue)',
        SafetyFailMode.warnOnly => 'Warn Only',
      };

  String get description => switch (this) {
        SafetyFailMode.failClosed =>
          'Treat unavailable safety data as unsafe and park/pause equipment',
        SafetyFailMode.failOpen =>
          'Treat unavailable safety data as safe and continue operations',
        SafetyFailMode.warnOnly =>
          'Continue operations and show a warning when safety data is '
              'unavailable',
      };

  /// What this mode does while no weather or safety data arrives, by the
  /// sequencer's no-data table: fail closed treats it as unsafe weather (with
  /// auto-park on the mount parks and the run ends, otherwise the run holds),
  /// fail open carries on, warn only keeps the last reading.
  String get noDataConsequence => switch (this) {
        SafetyFailMode.failClosed =>
          'With $label, missing data counts as unsafe: with auto-park on the '
              'mount parks and the run ends; with it off the run holds until '
              'the sky reads safe.',
        SafetyFailMode.failOpen =>
          'With $label, missing data counts as safe and imaging goes on '
              'unchecked.',
        SafetyFailMode.warnOnly =>
          'With $label, imaging goes on without weather data and a warning '
              'is shown; a run already held for unsafe weather stays held.',
      };

  /// The modes, in the order the settings pages present them.
  static const List<SafetyFailMode> choices = [
    SafetyFailMode.failClosed,
    SafetyFailMode.failOpen,
    SafetyFailMode.warnOnly,
  ];
}
