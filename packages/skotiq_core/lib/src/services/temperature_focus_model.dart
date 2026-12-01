import '../settings/app_settings_state.g.dart';
import 'focus_temperature_fit.dart';

/// The temperature compensation both compensators apply: the app's while no
/// run is going, and a run's before each light frame. The steps per degree
/// are the operator's Focuser setting.
class TemperatureCompensation {
  final bool enabled;

  /// Focuser steps per degree Celsius the focuser is moved by.
  final double stepsPerDegree;

  /// The smallest correction worth a move.
  final int minSteps;

  const TemperatureCompensation({
    required this.enabled,
    required this.stepsPerDegree,
    required this.minSteps,
  });

  factory TemperatureCompensation.of(AppSettingsState settings) =>
      TemperatureCompensation(
        enabled: settings.tempCompensation,
        stepsPerDegree: settings.tempCoefficient,
        minSteps: AppSettingDefs.tempCompensationMinSteps.clean(
          settings.tempCompensationMinSteps,
        ),
      );

  /// The run configuration's `temperature_compensation`.
  Map<String, Object?> runConfig() => {
    'enabled': enabled,
    'steps_per_degree': stepsPerDegree,
    'min_steps': minSteps,
  };
}

/// How best focus follows temperature for one equipment profile and filter.
///
/// [learned] is the line the filter's autofocus outcomes and the manual
/// points of the profile taken through it trace. [compensation] is what moves
/// the focuser; its steps per degree are an explicit setting, so the line is
/// shown beside it and never moves the focuser.
class TemperatureFocusModel {
  /// The filter the model is for; null for points taken without one.
  final String? filterName;
  final TemperatureCompensation compensation;
  final FocusTemperatureLine? learned;

  /// How many autofocus outcomes and manual points the line was fitted from.
  final int autofocusSamples;
  final int manualPoints;

  const TemperatureFocusModel({
    required this.filterName,
    required this.compensation,
    required this.learned,
    required this.autofocusSamples,
    required this.manualPoints,
  });

  /// Fits [learned] through [autofocus] and [manual], the samples of one
  /// profile and [filterName].
  factory TemperatureFocusModel.fit({
    required String? filterName,
    required TemperatureCompensation compensation,
    required List<FocusSample> autofocus,
    required List<FocusSample> manual,
  }) => TemperatureFocusModel(
    filterName: filterName,
    compensation: compensation,
    learned: fitFocusTemperatureLine([...autofocus, ...manual]),
    autofocusSamples: autofocus.length,
    manualPoints: manual.length,
  );
}
