part of '../network_backend.dart';

mixin _NetworkBackendPlanningAccessoryOperations on NetworkBackendTransport {
  Future<Map<String, dynamic>> awaitOperationResult(
    Map<String, dynamic> response, {
    required String operation,
    required Duration timeout,
  });

  Future<void> syncMountToCoordinates(double ra, double dec) async {
    await _post(
      FramingApi.syncMount,
      body: SkySyncRequest(ra: ra, dec: dec).toJson(),
    );
  }

  Future<Map<String, dynamic>> getCurrentPosition() async {
    final response = await _get(FramingApi.getCurrentPosition);
    return response;
  }

  Future<void> abortSlew() async {
    await _post(FramingApi.abortSlew);
  }

  // The headless endpoints require an explicit deviceId. Keep it on every
  // command/status/capability request so multi-dome hosts and the server's
  // connected-device validation address the same physical device.

  @override
  Future<void> domeOpenShutter(String deviceId) async {
    await _post(DomeApi.open, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> domeCloseShutter(String deviceId) async {
    await _post(DomeApi.close, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> domeSlewToAzimuth(String deviceId, double azimuth) async {
    await _post(
      DomeApi.slew,
      body: DomeSlewRequest(deviceId: deviceId, azimuth: azimuth).toJson(),
    );
  }

  /// Enable/disable dome-mount sync (slaving)
  @override
  Future<void> domeSetSlaved(String deviceId, bool slaved) async {
    await _post(
      DomeApi.domeSync,
      body: DomeSyncRequest(deviceId: deviceId, enable: slaved).toJson(),
    );
  }

  @override
  Future<void> domePark(String deviceId) async {
    await _post(DomeApi.park, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> domeFindHome(String deviceId) async {
    await _post(DomeApi.home, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> domeAbortSlew(String deviceId) async {
    await _post(DomeApi.halt, body: DeviceCommand(deviceId).toJson());
  }

  /// Typed dome telemetry for the equipment card's live readouts. Fails
  /// loudly when the host reports the dome disconnected rather than returning
  /// a default-valued status the card would render as real hardware state.
  @override
  Future<HardwareDomeStatus> getHardwareDomeStatus(String deviceId) async {
    final reading = DomeStatusReading.fromJson(
      await _get(DomeApi.status, query: {'deviceId': deviceId}),
    );
    if (!reading.connected) {
      throw StateError('Dome $deviceId is not connected on the host');
    }
    return HardwareDomeStatus.fromReading(reading);
  }

  @override
  Future<HardwareWeatherConditions> getHardwareWeatherConditions(
    String deviceId,
  ) async {
    final json = await _get(WeatherApi.getCurrent);
    if (json['hardwareConnected'] != true || json['deviceId'] != deviceId) {
      throw StateError('Weather device $deviceId is not connected on the host');
    }
    double? number(String key) => (json[key] as num?)?.toDouble();
    return HardwareWeatherConditions(
      temperature: number('temperature'),
      humidity: number('humidity'),
      pressure: number('pressure'),
      cloudCover: number('cloudCover'),
      dewPoint: number('dewPoint'),
      windSpeed: number('windSpeedMps'),
      windDirection: number('windDirection'),
      skyQuality: number('skyQuality'),
      skyTemperature: number('skyTemperature'),
      rainRate: number('rainRate'),
    );
  }

  @override
  Future<bool> getHardwareSafetyStatus(String deviceId) async {
    final json = await getSafetyStatus(deviceId: deviceId);
    if (json['connected'] != true || json['isSafe'] is! bool) {
      throw StateError('Safety monitor $deviceId did not return a valid state');
    }
    return json['isSafe'] as bool;
  }

  Future<Map<String, dynamic>> getSafetySettings() async {
    return await _get(SafetyMonitorApi.getSafetySettings);
  }

  Future<void> updateSafetySettings(Map<String, dynamic> settings) async {
    await _post(SafetyMonitorApi.updateSafetySettings, body: settings);
  }

  // The headless endpoints validate the addressed connected device. Preserve
  // [deviceId] on every remote command just as the local FFI backend does.

  @override
  Future<void> coverOpen(String deviceId) async {
    await _post(AuxiliaryApi.coverOpen, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> coverClose(String deviceId) async {
    await _post(
      AuxiliaryApi.coverClose,
      body: DeviceCommand(deviceId).toJson(),
    );
  }

  @override
  Future<void> calibratorOn(String deviceId, int brightness) async {
    await _post(
      AuxiliaryApi.calibratorOn,
      body: CalibratorOnRequest(
        deviceId: deviceId,
        brightness: brightness,
      ).toJson(),
    );
  }

  @override
  Future<void> calibratorOff(String deviceId) async {
    await _post(
      AuxiliaryApi.calibratorOff,
      body: DeviceCommand(deviceId).toJson(),
    );
  }

  /// Predict focus position for temperature
  Future<Map<String, dynamic>> predictFocusPosition({
    required double temperature,
    String? filter,
  }) async {
    return await _get(
      FocusModelApi.predictFocus,
      query: {'temperature': temperature, if (filter != null) 'filter': filter},
    );
  }

  Future<Map<String, dynamic>> shouldRefocus({
    required double currentTemp,
    required double lastFocusTemp,
    int? maxDriftSteps,
  }) async {
    return await _get(
      FocusModelApi.shouldRefocus,
      query: {
        'currentTemp': currentTemp,
        'lastFocusTemp': lastFocusTemp,
        if (maxDriftSteps != null) 'maxDriftSteps': maxDriftSteps,
      },
    );
  }

  // Safety monitor

  Future<Map<String, dynamic>> getSafetyStatus({String? deviceId}) async {
    return await _get(
      SafetyMonitorApi.safetyStatus,
      query: deviceId != null ? {'deviceId': deviceId} : null,
    );
  }
}
