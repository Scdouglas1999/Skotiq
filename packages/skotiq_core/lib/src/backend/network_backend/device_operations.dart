part of '../network_backend.dart';

// Long-running device commands use the shared job transport implemented by
// _NetworkBackendRemoteOperations.

mixin _NetworkBackendDeviceOperations on NetworkBackendTransport {
  @override
  void invalidateDeviceCache() {
    Log.info('[NetworkBackend] Cache invalidated', source: 'NetworkBackend');
    _cachedDevices = null;
    _cachedDevicesByType = null;
    _cacheTimestamp = null;
  }

  Future<Map<String, dynamic>> awaitOperationResult(
    Map<String, dynamic> response, {
    required String operation,
    required Duration timeout,
  });

  List<DeviceInfo>? _cachedDevices;
  Map<DeviceType, List<DeviceInfo>>? _cachedDevicesByType;
  DateTime? _cacheTimestamp;
  static const _cacheDuration = Duration(seconds: 30);
  Future<List<DeviceInfo>>? _ongoingDiscovery;

  @override
  Future<List<DeviceInfo>> discoverDevices(DeviceType deviceType) async {
    if (_cachedDevices != null &&
        _cacheTimestamp != null &&
        DateTime.now().difference(_cacheTimestamp!) < _cacheDuration) {
      Log.info(
        '[NetworkBackend] Using cached device list (${_cachedDevices!.length} devices)',
        source: 'NetworkBackend',
      );
      _cachedDevicesByType ??= _indexCachedDevicesByType(_cachedDevices!);
    } else if (_ongoingDiscovery != null) {
      Log.info(
        '[NetworkBackend] Waiting for ongoing discovery...',
        source: 'NetworkBackend',
      );
      _cachedDevices = await _ongoingDiscovery!;
      _cachedDevicesByType = _indexCachedDevicesByType(_cachedDevices!);
    } else {
      Log.info(
        '[NetworkBackend] Starting new device discovery...',
        source: 'NetworkBackend',
      );
      _ongoingDiscovery = _fetchDevicesFromServer();
      try {
        _cachedDevices = await _ongoingDiscovery!;
        _cachedDevicesByType = _indexCachedDevicesByType(_cachedDevices!);
        _cacheTimestamp = DateTime.now();
        Log.info(
          '[NetworkBackend] Cached ${_cachedDevices!.length} devices',
          source: 'NetworkBackend',
        );
      } finally {
        _ongoingDiscovery = null;
      }
    }

    final filtered = List<DeviceInfo>.from(
      _cachedDevicesByType?[deviceType] ?? const <DeviceInfo>[],
    );

    Log.info(
      '[NetworkBackend] Returning ${filtered.length} ${deviceType.name} devices',
      source: 'NetworkBackend',
    );
    return filtered;
  }

  Map<DeviceType, List<DeviceInfo>> _indexCachedDevicesByType(
    List<DeviceInfo> devices,
  ) => {
    for (final type in DeviceType.values)
      type: [
        for (final device in devices)
          if (device.deviceType == type) device,
      ],
  };

  Future<List<DeviceInfo>> _fetchDevicesFromServer() async {
    // A discovery is a scan of the host's hardware, run once per ask.
    final response = await _post(
      DeviceDiscoveryApi.discoverDevices,
      maxAttempts: 1,
    );
    return _rowsFromJson(response['devices'], DeviceInfo.fromJson);
  }

  @override
  Future<List<DeviceInfo>> discoverIndiAtAddress(String host, int port) =>
      _discoverAtAddress(DeviceDiscoveryApi.discoverIndiAtAddress, host, port);

  @override
  Future<List<DeviceInfo>> discoverAlpacaAtAddress(String host, int port) =>
      _discoverAtAddress(
        DeviceDiscoveryApi.discoverAlpacaAtAddress,
        host,
        port,
      );

  Future<List<DeviceInfo>> _discoverAtAddress(
    ApiEndpoint endpoint,
    String host,
    int port,
  ) async {
    final response = await _get(
      endpoint,
      query: {'host': host, 'port': port.toString()},
    );
    return _rowsFromJson(response['devices'], DeviceInfo.fromJson);
  }

  @override
  Future<void> connectDevice(
    DeviceType deviceType,
    String deviceId, {
    // The host connects through its own DeviceService, which expects the
    // model its active profile names.
    String? expectedModel,
  }) {
    return _dedupedConnectOp(deviceType, deviceId, DeviceApi.connectDevice);
  }

  @override
  Future<void> disconnectDevice(DeviceType deviceType, String deviceId) {
    return _dedupedConnectOp(deviceType, deviceId, DeviceApi.disconnectDevice);
  }

  /// Shared connect/disconnect dispatch with in-flight dedupe and NO retry.
  ///
  /// Dedupe: if the SAME operation (connect, or disconnect) for the same
  /// `<type>:<id>` is already pending, returns the existing future rather than
  /// firing a second POST — this kills the double-dispatch that piled up on the
  /// host's serial mount. The endpoint is part of the key so a disconnect is
  /// never collapsed into an in-flight connect (or vice versa) and silently
  /// dropped.
  ///
  /// Non-retry: connect/disconnect go through `_post(..., maxAttempts: 1)` so a
  /// slow/timed-out connect is NEVER auto-resent. A slave-side timeout on a
  /// connect that is actually succeeding must be a no-op on the host (which is
  /// now idempotent), not a duplicate POST. GET retries are unaffected.
  Future<void> _dedupedConnectOp(
    DeviceType deviceType,
    String deviceId,
    ApiEndpoint endpoint,
  ) {
    final key = '${endpoint.route.path}|${deviceType.name}:$deviceId';
    final existing = _inFlightConnectOps[key];
    if (existing != null) {
      Log.info(
        '[NetworkBackend] ${endpoint.route.path} already in flight for $key; '
        'reusing pending request',
        source: 'NetworkBackend',
      );
      return existing;
    }
    final future = () async {
      await _post(
        endpoint,
        body: DeviceConnectRequest(
          deviceType: deviceType.name,
          deviceId: deviceId,
        ).toJson(),
        maxAttempts: 1,
      );
    }();
    _inFlightConnectOps[key] = future;
    return future.whenComplete(() {
      // Only clear if it's still OUR future (a later op replaced it otherwise).
      if (identical(_inFlightConnectOps[key], future)) {
        _inFlightConnectOps.remove(key);
      }
    });
  }

  @override
  Future<void> rescanDevices() async {
    // The host re-enumerates its buses; the next discovery reads its new list.
    await _post(DeviceDiscoveryApi.rescanDevices);
    invalidateDeviceCache();
  }

  @override
  Future<List<DeviceInfo>> getConnectedDevices() async {
    final response = await _get(DeviceDiscoveryApi.getConnectedDevices);
    return _rowsFromJson(response['devices'], DeviceInfo.fromJson);
  }

  @override
  Future<void> cameraStartExposure({
    required String deviceId,
    required double exposureTime,
    required FrameType frameType,
    int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    int? x,
    int? y,
    int? width,
    int? height,
  }) async {
    // Non-idempotent: starting an exposure actuates the camera. A transient
    // transport retry after a timeout could launch a SECOND exposure on a host
    // that already received and began the first, so this POST is pinned to a
    // single attempt (no auto-retry), mirroring connect/disconnect. The user
    // (or sequencer) re-issues if it genuinely failed.
    await _post(
      DeviceApi.cameraExpose,
      body: CameraExposeRequest(
        deviceId: deviceId,
        exposureTime: exposureTime,
        frameType: frameType.record,
        gain: gain,
        offset: offset,
        binX: binX,
        binY: binY,
        x: x,
        y: y,
        width: width,
        height: height,
      ).toJson(),
      maxAttempts: 1,
      // The host answers only after the whole exposure, download and
      // processing, so the exposure time is added to the usual allowance.
      timeout: Duration(
        milliseconds:
            requestTimeout.inMilliseconds + (exposureTime * 1000).ceil(),
      ),
    );
  }

  @override
  Future<void> cameraAbortExposure(String deviceId) async {
    await _post(DeviceApi.cameraAbort, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<Uint8List> cameraLiveViewFrame(String deviceId) async {
    try {
      return await _downloadBytes(
        DeviceApi.cameraLiveViewFrame,
        query: {'deviceId': deviceId},
      );
    } on ServerError catch (e) {
      if (e.code == 'live_view_unavailable' ||
          e.code == 'not_supported' ||
          e.httpStatus == 503) {
        throw dart_error.SkotiqError(
          category: dart_error.BackendErrorCategory.validation,
          message: e.message,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> cameraSetCooling({
    required String deviceId,
    required bool enabled,
    double? targetTemp,
  }) async {
    await _post(
      DeviceApi.cameraSetCooling,
      body: CameraCoolingRequest(
        deviceId: deviceId,
        enabled: enabled,
        targetTemp: targetTemp,
      ).toJson(),
    );
  }

  @override
  Future<List<RetainedCapture>> cameraRetainedCaptures() async {
    final response = await _get(DeviceApi.cameraGetRetainedCaptures);
    return [
      for (final capture in (response['captures'] as List? ?? const []))
        RetainedCapture.fromJson(Map<String, dynamic>.from(capture as Map)),
    ];
  }

  @override
  Future<String> cameraRetrieveRetainedCapture(
    String deviceId,
    String location,
  ) async {
    final response = await _post(
      DeviceApi.cameraRetrieveRetainedCapture,
      body: RetainedCaptureRequest(
        deviceId: deviceId,
        location: location,
      ).toJson(),
    );
    return RetainedCaptureSaved.fromJson(response).savedTo;
  }

  @override
  Future<void> cameraSetGain(String deviceId, int gain) async {
    await _post(
      DeviceApi.cameraSetGain,
      body: CameraGainRequest(deviceId: deviceId, gain: gain).toJson(),
    );
  }

  @override
  Future<void> cameraSetOffset(String deviceId, int offset) async {
    await _post(
      DeviceApi.cameraSetOffset,
      body: CameraOffsetRequest(deviceId: deviceId, offset: offset).toJson(),
    );
  }

  @override
  Future<CameraRecommendedSettings> cameraGetRecommendedSettings(
    String deviceId,
  ) async {
    return cameraRecommendedSettingsFromJson(
      await _get(
        DeviceApi.cameraGetRecommendedSettings,
        query: {'deviceId': deviceId},
      ),
    );
  }

  @override
  Future<GuiderForMove> mountSlewToCoordinates(
    String deviceId,
    double ra,
    double dec, {
    bool guiderSilentOk = false,
  }) {
    return _mountMove(
      DeviceApi.mountSlew,
      MountSlewRequest(
        deviceId: deviceId,
        ra: ra,
        dec: dec,
        guiderSilentOk: guiderSilentOk,
      ).toJson(),
    );
  }

  /// Sends a mount move to the host, which owns the guider rule
  /// ([GuiderForMove]), and reads back what the guider did.
  Future<GuiderForMove> _mountMove(
    ApiEndpoint endpoint,
    Map<String, dynamic> body,
  ) async {
    try {
      return GuiderForMove.fromResponse(await _post(endpoint, body: body));
    } on ServerError catch (e) {
      if (e.code == GuiderNotAnsweringException.code) {
        throw GuiderNotAnsweringException(e.details?['reason'] as String?);
      }
      rethrow;
    }
  }

  @override
  Future<void> mountSync(String deviceId, double ra, double dec) async {
    await _post(
      DeviceApi.mountSync,
      body: MountSyncRequest(deviceId: deviceId, ra: ra, dec: dec).toJson(),
    );
  }

  @override
  Future<GuiderForMove> mountPark(String deviceId, {bool forSafety = false}) {
    return _mountMove(
      DeviceApi.mountPark,
      MountParkRequest(deviceId: deviceId, forSafety: forSafety).toJson(),
    );
  }

  @override
  Future<void> mountUnpark(String deviceId) async {
    await _post(DeviceApi.mountUnpark, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> mountSetTracking(String deviceId, bool enabled) async {
    await _post(
      DeviceApi.mountSetTracking,
      body: MountTrackingRequest(deviceId: deviceId, enabled: enabled).toJson(),
    );
  }

  @override
  Future<void> mountPulseGuide({
    required String deviceId,
    required String direction,
    required int durationMs,
  }) async {
    // A guide pulse is relative, time-based actuation. If the host applies it
    // but the response times out, retrying would apply a second correction and
    // can turn a small guide error into a large one. Keep this at-most-once,
    // matching move-axis and other non-idempotent hardware commands.
    await _post(
      DeviceApi.mountPulseGuide,
      body: MountPulseGuideRequest(
        deviceId: deviceId,
        direction: direction,
        durationMs: durationMs,
      ).toJson(),
      maxAttempts: 1,
    );
  }

  @override
  Future<void> mountAbort(String deviceId) async {
    await _post(DeviceApi.mountAbort, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<dynamic> mountGetStatus(String deviceId) async {
    return await _get(DeviceApi.mountGetStatus, query: {'deviceId': deviceId});
  }

  @override
  Future<void> mountSetTrackingRate(String deviceId, int rate) async {
    await _post(
      DeviceApi.mountSetTrackingRate,
      body: MountTrackingRateRequest(deviceId: deviceId, rate: rate).toJson(),
    );
  }

  @override
  Future<void> mountMoveAxis(
    String deviceId,
    int axis,
    double rate, {
    int? rateIndex,
  }) async {
    // Non-idempotent relative actuation: a duplicate move-axis after a
    // transient-timeout retry can leave the axis slewing at a rate the operator
    // already cancelled (or double-applied), so this POST is pinned to a single
    // attempt with no auto-retry, mirroring connect/disconnect.
    await _post(
      DeviceApi.mountMoveAxis,
      body: MountMoveAxisRequest(
        deviceId: deviceId,
        axis: axis,
        rate: rate,
        rateIndex: rateIndex,
      ).toJson(),
      maxAttempts: 1,
    );
  }

  @override
  Future<GuiderForMove> mountSlewAltAz(
    String deviceId,
    double altitude,
    double azimuth, {
    bool guiderSilentOk = false,
  }) {
    return _mountMove(
      DeviceApi.mountSlewAltAz,
      MountSlewAltAzRequest(
        deviceId: deviceId,
        altitude: altitude,
        azimuth: azimuth,
        guiderSilentOk: guiderSilentOk,
      ).toJson(),
    );
  }

  @override
  Future<GuiderForMove> mountFindHome(String deviceId) {
    return _mountMove(
      DeviceApi.mountHomeFindHome,
      DeviceCommand(deviceId).toJson(),
    );
  }

  @override
  Future<void> mountSetPark(String deviceId) async {
    await _post(DeviceApi.mountSetPark, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<MountSiteCapabilities> mountSiteCapabilities(String deviceId) async {
    return mountSiteCapabilitiesFromJson(
      await _get(
        DeviceApi.mountSiteCapabilities,
        query: {'deviceId': deviceId},
      ),
    );
  }

  @override
  Future<MountSite> mountGetSite(String deviceId) async {
    return mountSiteFromJson(
      await _get(DeviceApi.mountGetSite, query: {'deviceId': deviceId}),
    );
  }

  @override
  Future<void> mountSetSite(
    String deviceId,
    double latitudeDeg,
    double longitudeDeg,
    double? elevationM,
  ) async {
    await _post(
      DeviceApi.mountSetSite,
      body: MountSetSiteRequest(
        deviceId: deviceId,
        latitudeDeg: latitudeDeg,
        longitudeDeg: longitudeDeg,
        elevationM: elevationM,
      ).toJson(),
    );
  }

  @override
  Future<MountTimeInfo> mountGetTime(String deviceId) async {
    return mountTimeInfoFromJson(
      await _get(DeviceApi.mountGetTime, query: {'deviceId': deviceId}),
    );
  }

  @override
  Future<void> mountSetTime(
    String deviceId,
    int utcUnixSeconds,
    double utcOffsetHours,
  ) async {
    await _post(
      DeviceApi.mountSetTime,
      body: MountSetTimeRequest(
        deviceId: deviceId,
        utcUnixSeconds: utcUnixSeconds,
        utcOffsetHours: utcOffsetHours,
      ).toJson(),
    );
  }

  @override
  Future<void> focuserMoveTo(String deviceId, int position) async {
    await _post(
      DeviceApi.focuserMoveTo,
      body: DevicePositionRequest(
        deviceId: deviceId,
        position: position,
      ).toJson(),
    );
  }

  @override
  Future<void> focuserMoveRelative(String deviceId, int delta) async {
    // Non-idempotent: `delta` is applied relative to the current position, so a
    // retried POST after a transient timeout would move the focuser by 2*delta.
    // Pinned to a single attempt (no auto-retry), mirroring connect/disconnect.
    // The absolute `focuser/move-to` above is idempotent and keeps retries.
    await _post(
      DeviceApi.focuserMoveRelative,
      body: FocuserMoveRelativeRequest(
        deviceId: deviceId,
        delta: delta,
      ).toJson(),
      maxAttempts: 1,
    );
  }

  @override
  Future<void> focuserHalt(String deviceId) async {
    await _post(DeviceApi.focuserHalt, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<AutofocusResult> autofocusStart(AutofocusRequest request) async {
    final start = await _post(
      DeviceApi.autofocusStart,
      body: request.toWireJson(),
    );
    final response = await awaitOperationResult(
      start,
      operation: 'autofocus',
      timeout: const Duration(minutes: 30),
    );

    return AutofocusResult.fromJson(response);
  }

  @override
  Future<String> focuserBacklashCalibrationStart({
    required String deviceId,
    required String cameraId,
    required String configJson,
  }) async {
    final start = await _post(
      DeviceApi.focuserBacklashCalibrationStart,
      body: BacklashCalibrationStartRequest(
        deviceId: deviceId,
        cameraId: cameraId,
        config: configJson,
      ).toJson(),
    );
    final response = await awaitOperationResult(
      start,
      operation: 'focuser backlash calibration',
      timeout: _backlashCalibrationTimeout,
    );
    final outcome = response['outcome'];
    if (outcome is! Map) {
      throw StateError(
        'The host finished the backlash calibration but returned no outcome',
      );
    }
    return jsonEncode(outcome);
  }

  @override
  Future<void> focuserBacklashCalibrationCancel() async {
    await _post(DeviceApi.focuserBacklashCalibrationCancel, body: const {});
  }

  @override
  Future<String> focuserBacklashCalibrationPlan({
    required String configJson,
    required int centerPosition,
  }) async {
    final response = await _post(
      DeviceApi.focuserBacklashCalibrationPlan,
      body: BacklashCalibrationPlanRequest(
        config: configJson,
        centerPosition: centerPosition,
      ).toJson(),
    );
    final plan = response['plan'];
    if (plan is! Map) {
      throw StateError('The host returned no backlash calibration plan');
    }
    return jsonEncode(plan);
  }

  /// Both scans plus focuser travel; native caps its own run at 20 minutes, so
  /// the client waits a little longer than that rather than abandoning a run
  /// that is still going.
  static const Duration _backlashCalibrationTimeout = Duration(minutes: 25);

  @override
  Future<void> autofocusCancel() async {
    await _post(DeviceApi.autofocusCancel);
  }

  @override
  Future<void> filterWheelSetPosition(String deviceId, int position) async {
    await _post(
      DeviceApi.filterWheelSetPosition,
      body: DevicePositionRequest(
        deviceId: deviceId,
        position: position,
      ).toJson(),
    );
  }

  @override
  Future<List<String>> filterWheelGetNames(String deviceId) async {
    final response = await _get(
      DeviceApi.filterWheelGetNames,
      query: {'deviceId': deviceId},
    );
    return FilterWheelNames.fromJson(response).names;
  }

  @override
  Future<void> filterWheelSetNames(String deviceId, List<String> names) async {
    await _post(
      DeviceApi.filterWheelSetNames,
      body: FilterWheelNames(deviceId: deviceId, names: names).toJson(),
    );
  }

  @override
  Future<void> filterWheelSetByName(String deviceId, String name) async {
    await _post(
      DeviceApi.filterWheelSetByName,
      body: FilterWheelByNameRequest(deviceId: deviceId, name: name).toJson(),
    );
  }

  @override
  Future<void> rotatorMoveTo(String deviceId, double angle) async {
    await _post(
      DeviceApi.rotatorMoveTo,
      body: RotatorMoveToRequest(deviceId: deviceId, angle: angle).toJson(),
    );
  }

  @override
  Future<void> rotatorMoveRelative(String deviceId, double delta) async {
    // Non-idempotent: `delta` is applied relative to the current angle, so a
    // retried POST after a transient timeout would rotate by 2*delta. Pinned to
    // a single attempt (no auto-retry), mirroring connect/disconnect. The
    // absolute `rotator/move-to` above is idempotent and keeps retries.
    await _post(
      DeviceApi.rotatorMoveRelative,
      body: RotatorMoveRelativeRequest(
        deviceId: deviceId,
        delta: delta,
      ).toJson(),
      maxAttempts: 1,
    );
  }

  @override
  Future<double> rotatorGetAngle(String deviceId) async {
    final response = await _get(
      DeviceApi.rotatorGetStatus,
      query: {'deviceId': deviceId},
    );
    return RotatorStatus.fromJson(response).position;
  }

  @override
  Future<void> rotatorHalt(String deviceId) async {
    await _post(DeviceApi.rotatorHalt, body: DeviceCommand(deviceId).toJson());
  }

  @override
  Future<void> rotatorSetReverse(String deviceId, bool reverse) async {
    await _post(
      DeviceApi.rotatorSetReverse,
      body: RotatorReverseRequest(
        deviceId: deviceId,
        reverse: reverse,
      ).toJson(),
    );
  }

  @override
  Future<void> rotatorSyncToPa(String deviceId, double pa) async {
    await _post(
      DeviceApi.rotatorSync,
      body: RotatorSyncRequest(deviceId: deviceId, positionAngle: pa).toJson(),
    );
  }

  /// [maxWidth] asks the host for a smaller JPEG; the frame still comes
  /// back at the sensor's size (see [capturedImageFromRemoteJpegWire]), so
  /// overlays and zoom keep their geometry. Null is the full frame.
  @override
  Future<CapturedImageResult?> cameraGetLastImage(
    String deviceId, {
    int? maxWidth,
  }) async {
    try {
      final downloaded = await _downloadBytesWithHeaders(
        DeviceApi.cameraGetLastImageJpeg,
        query: {
          'deviceId': deviceId,
          if (maxWidth != null) 'maxWidth': '$maxWidth',
        },
      );
      final metaHeader = _headerValue(downloaded.headers, 'x-image-meta');
      if (metaHeader == null || metaHeader.isEmpty) {
        throw const dart_error.SkotiqError(
          category: dart_error.BackendErrorCategory.validation,
          message:
              'GET /api/camera/last-image/jpeg missing x-image-meta header',
        );
      }
      final image = await decodeRemoteJpegWire(
        jpegBytes: downloaded.bytes,
        metaHeaderBase64: metaHeader,
      );
      return image.withHostFrame(
        frameHostFromHeaders(
          path: _headerValue(downloaded.headers, kFrameHostPathHeader),
          at: _headerValue(downloaded.headers, kFrameHostAtHeader),
        ),
      );
    } on ServerError catch (e) {
      // No image cached yet.
      if (e.httpStatus == 404 || e.code == 'no_image') {
        return null;
      }
      rethrow;
    }
  }
}
