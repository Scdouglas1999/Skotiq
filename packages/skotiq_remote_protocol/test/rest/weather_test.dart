import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire_models.dart';

void main() {
  const document = WeatherSettingsDocument(
    forecastHoldsRun: true,
    starEvidenceOverridesForecast: false,
    requiredSafeDurationSeconds: 900,
    id: 1,
    preferredProvider: 'rainViewer',
    refreshIntervalSeconds: 300,
    triggerDistanceKm: 50.0,
    leadTimeMinutes: 30,
    cloudDensityThreshold: 40.0,
    weatherSafetyEnabled: true,
    maxHumidityPercent: 90.0,
    maxWindSpeedKph: 40.0,
    maxCloudCoverPercent: 60.0,
    autoParkEnabled: true,
    autoResumeEnabled: false,
  );

  test('the weather settings document reads back what the host wrote', () {
    final json = document.toJson();
    expect(json.keys.first, 'forecastHoldsRun');
    final read = WeatherSettingsDocument.fromJson(json);
    expect(read.toJson(), json);
  });

  test('every writable field is a document field', () {
    final fields = document.toJson().keys.toSet();
    expect(fields.containsAll(WeatherSettingsDocument.writableFields), isTrue);
    expect(fields, {
      ...WeatherSettingsDocument.writableFields,
      ...WeatherSettingsDocument.readOnlyFields,
    });
  });

  test('a document missing a field or holding the wrong type is refused', () {
    final json = document.toJson();
    expect(
      () => WeatherSettingsDocument.fromJson(
        {...json}..remove('weatherSafetyEnabled'),
      ),
      throwsFormatException,
    );
    expect(
      () =>
          WeatherSettingsDocument.fromJson({...json, 'leadTimeMinutes': '30'}),
      throwsFormatException,
    );
  });
}
