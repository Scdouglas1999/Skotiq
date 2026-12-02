import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/backend/device_types.dart';
import '../../models/equipment/equipment_models.dart';
import 'device_connection_notifier.dart';
import '../../services/device_service/device_ports.dart' show WeatherSink;

// Note: All async callbacks and stream listeners check `mounted`
// before updating state to prevent updates after disposal.

final weatherStateProvider =
    StateNotifierProvider<WeatherStateNotifier, WeatherState>((ref) {
      return WeatherStateNotifier(ref);
    });

class WeatherStateNotifier extends DeviceSlotNotifier<WeatherState>
    implements WeatherSink {
  WeatherStateNotifier(Ref ref)
    : super(ref, DeviceType.weather, const WeatherState());

  @override
  void updateConditions({
    double? temperature,
    double? humidity,
    double? pressure,
    double? cloudCover,
    double? dewPoint,
    double? windSpeed,
    double? windDirection,
    double? skyQuality,
    double? skyTemperature,
    double? rainRate,
    DateTime? sampledAt,
  }) {
    state = state.copyWith(
      temperature: temperature,
      humidity: humidity,
      pressure: pressure,
      cloudCover: cloudCover,
      dewPoint: dewPoint,
      windSpeed: windSpeed,
      windDirection: windDirection,
      skyQuality: skyQuality,
      skyTemperature: skyTemperature,
      rainRate: rainRate,
      lastUpdated: sampledAt ?? DateTime.now(),
    );
  }
}
