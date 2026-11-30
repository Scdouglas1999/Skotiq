part of '../network_backend.dart';

mixin _NetworkBackendGuidingOperations on NetworkBackendTransport {
  @override
  Future<bool> isPhd2Running({
    String host = 'localhost',
    int port = 4400,
  }) async {
    final response = await _get(
      GuidingApi.phd2IsRunning,
      query: {'host': host, 'port': port},
    );
    final running = response['running'];
    if (running is! bool) {
      throw const FormatException(
        'GET /api/phd2/running returned no boolean `running` field',
      );
    }
    return running;
  }

  @override
  Future<Phd2ProbeResult> phd2Probe({
    String host = 'localhost',
    int port = 4400,
  }) async {
    final response = await _get(
      GuidingApi.phd2Probe,
      query: {'host': host, 'port': port},
    );
    return Phd2ProbeResult.fromJson(response);
  }

  @override
  Future<void> phd2Connect({String host = 'localhost', int port = 4400}) async {
    await _post(GuidingApi.phd2Connect, body: {'host': host, 'port': port});
  }

  @override
  Future<void> phd2Disconnect() async {
    await _post(GuidingApi.phd2Disconnect);
  }

  /// Decode a star-image JSON envelope. `base64Decode` already yields a
  /// `Uint8List`, so no extra copy is needed.
  Phd2StarImage _starImageFromJson(Map<String, dynamic> response) {
    return Phd2StarImage(
      frame: response['frame'] as int,
      width: response['width'] as int,
      height: response['height'] as int,
      starX: (response['starX'] as num).toDouble(),
      starY: (response['starY'] as num).toDouble(),
      pixels: base64Decode(response['pixels'] as String),
    );
  }

  @override
  Future<List<String>> phd2GetAlgoParamNames({required String axis}) async {
    final response = await _get(
      GuidingApi.phd2GetAlgoParamNames,
      query: {'axis': axis},
    );
    // The server (handlePhd2GetAlgoParamNames) emits the list under the key
    // 'names' (alongside 'axis'); decoding 'params' here always yielded null and
    // threw on cast. Match the actual response envelope so the names decode.
    final names = response['names'] as List<dynamic>;
    return names.map((e) => e as String).toList();
  }

  @override
  Future<double> phd2GetAlgoParam({
    required String axis,
    required String name,
  }) async {
    final response = await _get(
      GuidingApi.phd2GetAlgoParam,
      query: {'axis': axis, 'name': name},
    );
    return (response['value'] as num).toDouble();
  }

  @override
  Future<void> phd2SetAlgoParam({
    required String axis,
    required String name,
    required double value,
  }) async {
    await _post(
      GuidingApi.phd2SetAlgoParam,
      body: {'axis': axis, 'name': name, 'value': value},
    );
  }

  @override
  Future<void> phd2ClearCalibration({String which = 'both'}) async {
    await _post(GuidingApi.phd2ClearCalibration, body: {'which': which});
  }

  @override
  Future<void> phd2FlipCalibration() async {
    await _post(GuidingApi.phd2FlipCalibration, body: {});
  }

  Phd2CalibrationData _calibrationFromJson(Map<String, dynamic> response) {
    final isCalibrated = response['isCalibrated'] as bool;
    return Phd2CalibrationData(
      isCalibrated: isCalibrated,
      rotationAngle: (response['raAngle'] as num?)?.toDouble(),
      raRate: (response['raRate'] as num?)?.toDouble(),
      decRate: (response['decRate'] as num?)?.toDouble(),
      calibratedAt: isCalibrated ? DateTime.now() : null,
    );
  }

  @override
  Future<void> guiderStartGuiding({
    double settlePixels = 1.0,
    double settleTime = 10.0,
    double settleTimeout = 60.0,
  }) async {
    await _post(
      GuidingApi.guiderStartGuiding,
      body: {
        'settlePixels': settlePixels,
        'settleTime': settleTime,
        'settleTimeout': settleTimeout,
      },
    );
  }

  @override
  Future<void> guiderStopGuiding() async {
    await _post(GuidingApi.guiderStopGuiding, body: {});
  }

  @override
  Future<void> guiderDither({
    double amount = 5.0,
    bool raOnly = false,
    double settlePixels = 1.0,
    double settleTime = 10.0,
    double settleTimeout = 60.0,
  }) async {
    await _post(
      GuidingApi.guiderDither,
      body: {
        'amount': amount,
        'raOnly': raOnly,
        'settlePixels': settlePixels,
        'settleTime': settleTime,
        'settleTimeout': settleTimeout,
      },
    );
  }

  @override
  Future<void> guiderLoop() async {
    await _post(GuidingApi.guiderLoop, body: {});
  }

  @override
  Future<void> guiderSetPaused(bool paused) async {
    await _post(GuidingApi.guiderSetPaused, body: {'paused': paused});
  }

  @override
  Future<(double, double)> guiderFindStar() async {
    final response = await _post(GuidingApi.guiderFindStar, body: {});
    return (
      (response['x'] as num).toDouble(),
      (response['y'] as num).toDouble(),
    );
  }

  @override
  Future<void> guiderSetLockPosition({
    required double x,
    required double y,
    bool exact = false,
  }) async {
    await _post(
      GuidingApi.guiderSetLockPosition,
      body: {'x': x, 'y': y, 'exact': exact},
    );
  }

  @override
  Future<(double, double)> guiderGetLockPosition() async {
    final response = await _get(GuidingApi.guiderGetLockPosition);
    return (
      (response['x'] as num).toDouble(),
      (response['y'] as num).toDouble(),
    );
  }

  @override
  Future<void> guiderDeselectStar() async {
    await _post(GuidingApi.guiderDeselectStar, body: {});
  }

  @override
  Future<Phd2StarImage> guiderGetStarImage({int size = 50}) async {
    final response = await _get(
      GuidingApi.guiderGetStarImage,
      query: {'size': size},
    );
    return _starImageFromJson(response);
  }

  @override
  Future<Phd2Status> guiderGetStatus() async =>
      Phd2Status.fromJson(await _get(GuidingApi.guiderGetStatus));

  @override
  Future<Phd2CalibrationData> guiderGetCalibration() async {
    final response = await _get(GuidingApi.guiderGetCalibration);
    return _calibrationFromJson(response);
  }

  @override
  Future<BuiltinGuiderConfig> builtinGuiderGetConfig() async {
    final response = await _get(GuidingApi.builtinGuiderGetConfig);
    return BuiltinGuiderConfig.fromJson(response);
  }

  @override
  Future<void> builtinGuiderSetConfig(BuiltinGuiderConfig config) async {
    await _post(GuidingApi.builtinGuiderSetConfig, body: config.toJson());
  }
}
