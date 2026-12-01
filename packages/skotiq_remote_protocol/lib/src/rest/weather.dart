/// Bodies of the weather routes (`WeatherApi`). The host writes them with
/// `toJson`; clients read them with the `fromJson` readers.
library;

import '../wire/json_fields.dart';

/// `GET /api/weather/settings`, and the `settings` of the
/// `POST /api/weather/settings` answer: the weather alert and safety
/// settings with the decision policy runs use.
class WeatherSettingsDocument {
  const WeatherSettingsDocument({
    required this.forecastHoldsRun,
    required this.starEvidenceOverridesForecast,
    required this.requiredSafeDurationSeconds,
    required this.id,
    required this.preferredProvider,
    required this.refreshIntervalSeconds,
    required this.triggerDistanceKm,
    required this.leadTimeMinutes,
    required this.cloudDensityThreshold,
    required this.weatherSafetyEnabled,
    required this.maxHumidityPercent,
    required this.maxWindSpeedKph,
    required this.maxCloudCoverPercent,
    required this.autoParkEnabled,
    required this.autoResumeEnabled,
  });

  final bool forecastHoldsRun;
  final bool starEvidenceOverridesForecast;
  final int requiredSafeDurationSeconds;
  final int id;

  /// A radar provider's name.
  final String preferredProvider;
  final int refreshIntervalSeconds;
  final double triggerDistanceKm;
  final int leadTimeMinutes;
  final double cloudDensityThreshold;
  final bool weatherSafetyEnabled;
  final double maxHumidityPercent;
  final double maxWindSpeedKph;
  final double maxCloudCoverPercent;
  final bool autoParkEnabled;
  final bool autoResumeEnabled;

  /// The fields a `POST /api/weather/settings` may set.
  static const writableFields = {
    'preferredProvider',
    'refreshIntervalSeconds',
    'triggerDistanceKm',
    'leadTimeMinutes',
    'cloudDensityThreshold',
    'weatherSafetyEnabled',
    'maxHumidityPercent',
    'maxWindSpeedKph',
    'maxCloudCoverPercent',
    'autoParkEnabled',
    'autoResumeEnabled',
    'forecastHoldsRun',
    'starEvidenceOverridesForecast',
  };

  /// Fields of the document a POST may carry back unchanged; setting them
  /// changes nothing.
  static const readOnlyFields = {'id', 'requiredSafeDurationSeconds'};

  Map<String, Object?> toJson() => {
    'forecastHoldsRun': forecastHoldsRun,
    'starEvidenceOverridesForecast': starEvidenceOverridesForecast,
    'requiredSafeDurationSeconds': requiredSafeDurationSeconds,
    'id': id,
    'preferredProvider': preferredProvider,
    'refreshIntervalSeconds': refreshIntervalSeconds,
    'triggerDistanceKm': triggerDistanceKm,
    'leadTimeMinutes': leadTimeMinutes,
    'cloudDensityThreshold': cloudDensityThreshold,
    'weatherSafetyEnabled': weatherSafetyEnabled,
    'maxHumidityPercent': maxHumidityPercent,
    'maxWindSpeedKph': maxWindSpeedKph,
    'maxCloudCoverPercent': maxCloudCoverPercent,
    'autoParkEnabled': autoParkEnabled,
    'autoResumeEnabled': autoResumeEnabled,
  };

  factory WeatherSettingsDocument.fromJson(Map<String, dynamic> json) {
    const row = 'weather settings';
    return WeatherSettingsDocument(
      forecastHoldsRun: requiredBool(json, 'forecastHoldsRun', row),
      starEvidenceOverridesForecast: requiredBool(
        json,
        'starEvidenceOverridesForecast',
        row,
      ),
      requiredSafeDurationSeconds: requiredInt(
        json,
        'requiredSafeDurationSeconds',
        row,
        min: 0,
      ),
      id: requiredInt(json, 'id', row, min: 0),
      preferredProvider: requiredString(json, 'preferredProvider', row),
      refreshIntervalSeconds: requiredInt(
        json,
        'refreshIntervalSeconds',
        row,
        min: 0,
      ),
      triggerDistanceKm: requiredDouble(json, 'triggerDistanceKm', row),
      leadTimeMinutes: requiredInt(json, 'leadTimeMinutes', row, min: 0),
      cloudDensityThreshold: requiredDouble(json, 'cloudDensityThreshold', row),
      weatherSafetyEnabled: requiredBool(json, 'weatherSafetyEnabled', row),
      maxHumidityPercent: requiredDouble(json, 'maxHumidityPercent', row),
      maxWindSpeedKph: requiredDouble(json, 'maxWindSpeedKph', row),
      maxCloudCoverPercent: requiredDouble(json, 'maxCloudCoverPercent', row),
      autoParkEnabled: requiredBool(json, 'autoParkEnabled', row),
      autoResumeEnabled: requiredBool(json, 'autoResumeEnabled', row),
    );
  }
}
