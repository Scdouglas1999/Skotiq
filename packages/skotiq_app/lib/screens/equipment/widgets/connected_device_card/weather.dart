part of '../connected_device_card.dart';

extension _WeatherCard on _ConnectedDeviceCardState {
  List<_DeviceMetric> _weatherMetrics() {
    final state = ref.watch(weatherStateProvider);
    final weatherColors = SkotiqColors.of(context);
    final hasRain = state.rainRate != null && state.rainRate! > 0;
    return [
      _DeviceMetric(
        value: state.temperature?.toStringAsFixed(1),
        unit: '°C',
        label: 'Temp',
      ),
      _DeviceMetric(
        value: state.humidity?.toStringAsFixed(0),
        unit: '%',
        label: 'Humidity',
      ),
      if (hasRain)
        _DeviceMetric(
          value: 'Rain',
          label: 'Alert',
          valueColor: weatherColors.error,
        )
      else
        _DeviceMetric(
          value: state.dewPoint?.toStringAsFixed(1),
          unit: '°C',
          label: 'Dew point',
        ),
    ];
  }

  List<(String, String)> _weatherTelemetry(SkotiqColors colors) {
    final state = ref.watch(weatherStateProvider);
    return [
      ('Device id', state.deviceId ?? 'Unknown'),
      (
        'Temperature',
        state.temperature != null
            ? '${state.temperature!.toStringAsFixed(1)}\u00B0C'
            : kReadoutUnknown
      ),
      (
        'Humidity',
        state.humidity != null
            ? '${state.humidity!.toStringAsFixed(1)}%'
            : kReadoutUnknown
      ),
      (
        'Dew Point',
        state.dewPoint != null
            ? '${state.dewPoint!.toStringAsFixed(1)}\u00B0C'
            : kReadoutUnknown
      ),
      (
        'Pressure',
        state.pressure != null
            ? '${state.pressure!.toStringAsFixed(1)} hPa'
            : kReadoutUnknown
      ),
      (
        'Wind Speed',
        state.windSpeedKph != null
            ? '${state.windSpeedKph!.toStringAsFixed(1)} km/h'
            : kReadoutUnknown
      ),
      (
        'Wind Direction',
        state.windDirection != null
            ? '${state.windDirection!.toStringAsFixed(0)}\u00B0'
            : kReadoutUnknown
      ),
      (
        'Cloud Cover',
        state.cloudCover != null
            ? '${state.cloudCover!.toStringAsFixed(0)}%'
            : kReadoutUnknown
      ),
      (
        'Sky Quality',
        state.skyQuality != null
            ? '${state.skyQuality!.toStringAsFixed(2)} mag/arcsec\u00B2'
            : kReadoutUnknown
      ),
      (
        'Sky Temp',
        state.skyTemperature != null
            ? '${state.skyTemperature!.toStringAsFixed(1)}\u00B0C'
            : kReadoutUnknown
      ),
      (
        'Rain Rate',
        state.rainRate != null
            ? '${state.rainRate!.toStringAsFixed(1)} mm/h'
            : kReadoutUnknown
      ),
      if (state.lastUpdated != null)
        (
          'Last Updated',
          '${RelativeTime.age(_tickNow().difference(state.lastUpdated!))} '
              'ago'
        ),
    ];
  }
}
