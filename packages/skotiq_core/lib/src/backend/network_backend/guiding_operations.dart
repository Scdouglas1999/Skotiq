part of '../network_backend.dart';

mixin _NetworkBackendGuidingOperations on NetworkBackendTransport {
  @override
  Future<bool> isPhd2Running({
    String host = 'localhost',
    int port = 4400,
  }) async {
    final response = await _get(
      GuidingApi.phd2IsRunning,
      query: Phd2Endpoint(host: host, port: port).toJson(),
    );
    return Phd2Running.fromJson(response).running;
  }

  @override
  Future<Phd2ProbeResult> phd2Probe({
    String host = 'localhost',
    int port = 4400,
  }) async {
    final response = await _get(
      GuidingApi.phd2Probe,
      query: Phd2Endpoint(host: host, port: port).toJson(),
    );
    return Phd2ProbeResult.fromJson(response);
  }

  @override
  Future<void> phd2Connect({String host = 'localhost', int port = 4400}) async {
    await _post(
      GuidingApi.phd2Connect,
      body: Phd2Endpoint(host: host, port: port).toJson(),
    );
  }

  @override
  Future<void> phd2Disconnect() async {
    await _post(GuidingApi.phd2Disconnect);
  }

  @override
  Future<List<String>> phd2GetAlgoParamNames({required String axis}) async {
    final response = await _get(
      GuidingApi.phd2GetAlgoParamNames,
      query: {'axis': axis},
    );
    return Phd2AlgoParamNames.fromJson(response).names;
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
    return Phd2AlgoParamValue.fromJson(response).value;
  }

  @override
  Future<void> phd2SetAlgoParam({
    required String axis,
    required String name,
    required double value,
  }) async {
    await _post(
      GuidingApi.phd2SetAlgoParam,
      body: Phd2AlgoParamValue(axis: axis, name: name, value: value).toJson(),
    );
  }

  @override
  Future<void> phd2ClearCalibration({String which = 'both'}) async {
    await _post(
      GuidingApi.phd2ClearCalibration,
      body: Phd2ClearCalibrationRequest(which: which).toJson(),
    );
  }

  @override
  Future<void> phd2FlipCalibration() async {
    await _post(GuidingApi.phd2FlipCalibration, body: {});
  }

  @override
  Future<void> guiderStartGuiding({
    double settlePixels = 1.0,
    double settleTime = 10.0,
    double settleTimeout = 60.0,
  }) async {
    await _post(
      GuidingApi.guiderStartGuiding,
      body: GuideSettleRequest(
        pixels: settlePixels,
        time: settleTime,
        timeout: settleTimeout,
      ).toJson(),
      timeout: _settleWait(settleTimeout) + guideCalibrationAllowance,
    );
  }

  /// The host answers a start or a dither once its guider settled, or once
  /// [settleTimeout] seconds ran out.
  Duration _settleWait(double settleTimeout) =>
      requestTimeout + Duration(milliseconds: (settleTimeout * 1000).ceil());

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
      body: GuideDitherRequest(
        amount: amount,
        raOnly: raOnly,
        settle: GuideSettleRequest(
          pixels: settlePixels,
          time: settleTime,
          timeout: settleTimeout,
        ),
      ).toJson(),
      timeout: _settleWait(settleTimeout),
    );
  }

  @override
  Future<void> guiderLoop() async {
    await _post(GuidingApi.guiderLoop, body: {});
  }

  @override
  Future<void> guiderSetPaused(bool paused) async {
    await _post(
      GuidingApi.guiderSetPaused,
      body: GuidePauseRequest(paused: paused).toJson(),
    );
  }

  @override
  Future<(double, double)> guiderFindStar() async {
    final star = GuidePixel.fromJson(
      await _post(GuidingApi.guiderFindStar, body: {}),
    );
    return (star.x, star.y);
  }

  @override
  Future<void> guiderSetLockPosition({
    required double x,
    required double y,
    bool exact = false,
  }) async {
    await _post(
      GuidingApi.guiderSetLockPosition,
      body: GuideLockRequest(x: x, y: y, exact: exact).toJson(),
    );
  }

  @override
  Future<(double, double)> guiderGetLockPosition() async {
    final lock = GuidePixel.fromJson(
      await _get(GuidingApi.guiderGetLockPosition),
    );
    return (lock.x, lock.y);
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
    return phd2StarImageFromWire(response);
  }

  @override
  Future<Phd2Status> guiderGetStatus() async =>
      Phd2Status.fromJson(await _get(GuidingApi.guiderGetStatus));

  @override
  Future<Phd2CalibrationData> guiderGetCalibration() async {
    final calibration = phd2CalibrationFromWire(
      await _get(GuidingApi.guiderGetCalibration),
    );
    return calibration.copyWith(
      calibratedAt: calibration.isCalibrated ? DateTime.now() : null,
    );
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
