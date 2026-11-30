part of '../ffi_backend.dart';

/// Strips control characters (CR/LF/tab) and collapses whitespace in device
/// names/descriptions. Serial drivers — e.g. an OnStep mount answering the
/// LX200 `:GVP#` product query — can leak raw `\r\n` from the wire straight
/// into the display name (`"Pegasus NYX-101#\r\n (COM4)"`), which then renders
/// as a broken multi-line entry in device pickers.
String _sanitizeDeviceText(String value) => value
    .replaceAll(RegExp(r'[\x00-\x1f]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

mixin _FfiDiscoveryCameraOperations on _FfiBackendBase {
  void stateCameraFrameDefaults(
    String deviceId, {
    int? gain,
    int? offset,
    String? readoutMode,
  }) => bridge.apiCameraStateFrameDefaults(
    deviceId: deviceId,
    gain: gain,
    offset: offset,
    readoutMode: readoutMode,
  );

  @override
  Future<List<DeviceInfo>> discoverDevices(DeviceType deviceType) async {
    final bridgeType = _toBridgeDeviceType(deviceType);
    final bridgeDevices = await _NativeProcessState.discovery.devices(
      bridgeType,
    );

    return bridgeDevices
        .map(
          (d) => DeviceInfo(
            id: d.id,
            name: _sanitizeDeviceText(d.name),
            deviceType: deviceType,
            driverType: _fromBridgeDriverType(d.driverType),
            description: _sanitizeDeviceText(d.description),
            driverVersion: d.driverVersion,
          ),
        )
        .toList();
  }

  @override
  Future<List<DeviceInfo>> discoverIndiAtAddress(String host, int port) async {
    final bridgeDevices = await _discoverAddressDevices(
      label: 'INDI',
      host: host,
      port: port,
      discover: () => bridge.apiDiscoverIndiAtAddress(host: host, port: port),
    );
    return bridgeDevices
        .map(
          (d) => DeviceInfo(
            id: d.id,
            name: _sanitizeDeviceText(d.name),
            deviceType: _fromBridgeDeviceType(d.deviceType),
            driverType: _fromBridgeDriverType(d.driverType),
            description: _sanitizeDeviceText(d.description),
            driverVersion: d.driverVersion,
          ),
        )
        .toList();
  }

  @override
  Future<List<DeviceInfo>> discoverAlpacaAtAddress(
    String host,
    int port,
  ) async {
    final bridgeDevices = await _discoverAddressDevices(
      label: 'Alpaca',
      host: host,
      port: port,
      discover: () => bridge.apiDiscoverAlpacaAtAddress(host: host, port: port),
    );
    return bridgeDevices
        .map(
          (d) => DeviceInfo(
            id: d.id,
            name: _sanitizeDeviceText(d.name),
            deviceType: _fromBridgeDeviceType(d.deviceType),
            driverType: _fromBridgeDriverType(d.driverType),
            description: _sanitizeDeviceText(d.description),
            driverVersion: d.driverVersion,
          ),
        )
        .toList();
  }

  /// Probe a specific INDI/Alpaca endpoint, propagating failure.
  ///
  /// A refused connection reaches the caller as
  /// `SkotiqError::connection_failed`, so "nothing answered at that
  /// address" is never reported as "answered, and listed no devices". The one
  /// caller that must survive an unreachable address — the startup sweep in
  /// `unified_discovery_provider` — wraps this call itself and reports the
  /// failure per backend.
  Future<List<bridge.DeviceInfo>> _discoverAddressDevices({
    required String label,
    required String host,
    required int port,
    required Future<List<bridge.DeviceInfo>> Function() discover,
  }) async {
    return discover();
  }

  @override
  Future<void> connectDevice(
    DeviceType deviceType,
    String deviceId, {
    String? expectedModel,
  }) async {
    // PHD2 is reached through its own client, not the device registry.
    if (isPhd2WireToken(deviceId)) {
      final endpoint = phd2Endpoint(deviceId);
      await phd2Connect(host: endpoint.host, port: endpoint.port);
      return;
    }

    if (!bridge.NativeBridge.isNativeAvailable) {
      throw Exception(
        'Cannot connect to $deviceId: Native bridge required but not available',
      );
    }

    final bridgeType = _toBridgeDeviceType(deviceType);
    try {
      if (expectedModel == null) {
        await bridge.apiConnectDevice(
          deviceType: bridgeType,
          deviceId: deviceId,
        );
      } else {
        await bridge.apiConnectDeviceExpecting(
          deviceType: bridgeType,
          deviceId: deviceId,
          expectedModel: expectedModel,
        );
      }
    } catch (e, stackTrace) {
      Log.error(
        'Native connection failed for $deviceId',
        source: _logSource,
        error: e,
        stackTrace: stackTrace,
      );
      throw DeviceConnectException(deviceId, e, reason: bridgeErrorMessage(e));
    }
  }

  @override
  Future<void> disconnectDevice(DeviceType deviceType, String deviceId) async {
    if (isPhd2WireToken(deviceId)) {
      await phd2Disconnect();
      return;
    }
    if (!bridge.NativeBridge.isNativeAvailable) return;
    // A connect is authoritative in Rust, so its disconnect must cross the
    // same boundary and a failure must surface rather than claim success.
    await bridge.apiDisconnectDevice(
      deviceType: _toBridgeDeviceType(deviceType),
      deviceId: deviceId,
    );
  }

  @override
  Future<void> rescanDevices() async {
    // Local host: drive the Rust hot-plug diff pass directly. This invalidates
    // the native discovery cache and emits device_discovered/device_lost events
    // for any deltas (see bridge/src/api/hotplug.rs::api_rescan_devices).
    // The sweep this side keeps goes with it, or a Scan right after would
    // list the devices from before the rescan.
    try {
      await bridge.apiRescanDevices();
    } finally {
      _NativeProcessState.discovery.forget();
    }
  }

  Future<bool> qhySdkAvailable() async =>
      bridge.NativeBridge.isNativeAvailable &&
      bridge.apiGetQhyDiscoveryStatus().sdkAvailable;

  Future<void> setQhyDiscoveryEnabled(bool enabled) async {
    if (!bridge.NativeBridge.isNativeAvailable) return;
    bridge.apiSetQhyDiscoveryEnabled(enabled: enabled);
  }

  /// The quirk table is keyed by the model name for most rows and by the
  /// device's family for the rest, so the bridge is given the id and the
  /// model name the driver reported.
  Future<List<DeviceQuirk>> deviceQuirks(String deviceId) async {
    // Only the native vendor drivers have entries; the table logs a warning
    // for an id it cannot key, such as a simulator's.
    final id = DeviceId.parse(deviceId);
    if (!bridge.NativeBridge.isNativeAvailable ||
        id.kind != DeviceDriverKind.native) {
      return const [];
    }
    String? name;
    for (final device in await _connectedNativeDevices()) {
      if (device.id == deviceId) name = device.name;
    }
    return [
      for (final quirk in bridge.apiGetDeviceQuirks(
        deviceId: deviceId,
        model: name,
      ))
        DeviceQuirk(category: quirk.category, description: quirk.description),
    ];
  }

  /// The native registry's connected devices. If the read fails, the last
  /// list it returned stands in so one failed poll does not report every
  /// device as gone.
  Future<List<bridge.DeviceInfo>> _connectedNativeDevices() async {
    if (bridge.NativeBridge.isNativeAvailable) {
      try {
        return _NativeProcessState.lastConnectedDevices = await bridge
            .apiGetConnectedDevices();
      } catch (e) {
        Log.warning(
          'Failed to read connected devices from native: $e',
          source: _logSource,
        );
      }
    }
    return _NativeProcessState.lastConnectedDevices;
  }

  @override
  Future<List<DeviceInfo>> getConnectedDevices() async {
    final bridgeDevices = await _connectedNativeDevices();

    return bridgeDevices
        .map(
          (d) => DeviceInfo(
            id: d.id,
            name: _sanitizeDeviceText(d.name),
            deviceType: _fromBridgeDeviceType(d.deviceType),
            driverType: _fromBridgeDriverType(d.driverType),
            description: _sanitizeDeviceText(d.description),
            driverVersion: d.driverVersion,
          ),
        )
        .toList();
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
    await bridge.apiCameraStartExposureConfigured(
      deviceId: deviceId,
      durationSecs: exposureTime,
      gain: gain,
      offset: offset,
      binX: binX,
      binY: binY,
      startX: x,
      startY: y,
      width: width,
      height: height,
      frameType: switch (frameType) {
        FrameType.light => bridge.FrameType.light,
        FrameType.dark => bridge.FrameType.dark,
        FrameType.flat => bridge.FrameType.flat,
        FrameType.bias => bridge.FrameType.bias,
        FrameType.darkFlat => bridge.FrameType.darkFlat,
        FrameType.snapshot => bridge.FrameType.snapshot,
      },
    );
  }

  @override
  Future<void> cameraAbortExposure(String deviceId) async {
    await _native(
      'cancelExposure',
      () => bridge.apiCameraCancelExposure(deviceId: deviceId),
    );
  }

  @override
  Future<Uint8List> cameraLiveViewFrame(String deviceId) async {
    return bridge.apiCameraCapturePreview(deviceId: deviceId);
  }

  @override
  Future<CapturedImageResult?> cameraGetLastImage(String deviceId) async {
    final bridgeImage = await bridge.apiGetLastImage(deviceId: deviceId);
    _scratchFrames.noteCapture(deviceId, bridgeImage.timestamp);

    return CapturedImageResult(
      width: bridgeImage.width,
      height: bridgeImage.height,
      displayData: bridgeImage.displayData,
      histogram: bridgeImage.histogram,
      stats: ImageStatsResult.fromBridge(bridgeImage.stats),
      exposureTime: bridgeImage.exposureTime,
      timestamp: bridgeImage.timestamp,
      isColor: bridgeImage.isColor,
    );
  }

  @override
  Future<List<int>> getLastRawImageData(String deviceId) async {
    return await bridge.apiGetLastRawImageData(deviceId: deviceId);
  }

  @override
  Future<String> saveFitsFromLastCapture({
    required String deviceId,
    required String filePath,
    required FitsWriteHeader headerData,
    bool keepCameraFile = false,
  }) async {
    return bridge.apiSaveFitsFromLastCapture(
      deviceId: deviceId,
      filePath: filePath,
      headerData: _toBridgeFitsHeader(headerData),
      keepCameraFile: keepCameraFile,
    );
  }

  @override
  Future<String> saveScratchFrameFromLastCapture({
    required String deviceId,
    required String name,
    required FitsWriteHeader headerData,
  }) async {
    if (name.isEmpty ||
        name.startsWith('.') ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw ArgumentError.value(name, 'name', 'not a plain file name');
    }
    final folder = await resolveSkotiqScratchFramesDirectory();
    final String path = '${folder.path}${Platform.pathSeparator}$name';
    // While the file is being written it holds no frame anyone can name.
    _scratchFrames.beginWrite(path);
    final String saved = await saveFitsFromLastCapture(
      deviceId: deviceId,
      filePath: path,
      headerData: headerData,
    );
    final DateTime? started = tryParseInstant(
      headerData.captureTimestamp,
      offsetless: Offsetless.utc,
    );
    if (started != null) _scratchFrames.saved(deviceId, saved, started);
    return saved;
  }

  /// Which frame each scratch path holds, by the capture start its saver
  /// gave it, and which camera capture that is.
  final ScratchFrameLedger _scratchFrames = ScratchFrameLedger();

  DateTime? scratchFrameAt(String path) => _scratchFrames.frameAt(path);

  ({String path, DateTime capturedAt})? scratchFrameOfCapture(
    String deviceId,
    String cameraTimestamp,
  ) => _scratchFrames.frameOfCapture(deviceId, cameraTimestamp);

  @override
  Future<void> updateFrameCards(
    String filePath,
    List<FitsKeywordWrite> cards,
  ) async {
    await bridge.apiUpdateFrameCards(
      filePath: filePath,
      cards: [
        for (final card in cards)
          bridge.FrameCardUpdate(
            keyword: card.keyword,
            stringValue: card.stringValue,
            intValue: card.intValue,
            doubleValue: card.doubleValue,
            comment: card.comment,
          ),
      ],
    );
  }

  @override
  Future<void> clearDeviceImage(String deviceId) async {
    await bridge.apiClearDeviceImage(deviceId: deviceId);
  }

  @override
  Future<void> cameraSetCooling({
    required String deviceId,
    required bool enabled,
    double? targetTemp,
  }) async {
    await _native(
      'setCameraCooler',
      () => bridge.setCameraCooler(
        deviceId: deviceId,
        enabled: enabled ? 1 : 0,
        targetTemp: targetTemp,
      ),
    );
  }

  @override
  Future<List<RetainedCapture>> cameraRetainedCaptures() async => [
    for (final kept in bridge.apiCameraRetainedCaptures())
      RetainedCapture(
        deviceId: kept.deviceId,
        cameraName: kept.cameraName,
        location: kept.location,
        inCameraMemory: kept.inCameraMemory,
        reason: kept.reason,
        retainedAt: DateTime.fromMillisecondsSinceEpoch(
          kept.retainedAtMs.toInt(),
          isUtc: true,
        ),
      ),
  ];

  @override
  Future<String> cameraRetrieveRetainedCapture(
    String deviceId,
    String location,
  ) => _native(
    'retrieveRetainedCapture',
    () => bridge.apiCameraRetrieveRetainedCapture(
      deviceId: deviceId,
      location: location,
    ),
  );

  @override
  Future<void> cameraSetGain(String deviceId, int gain) async {
    await _native(
      'setCameraGain',
      () => bridge.setCameraGain(deviceId: deviceId, gain: gain),
    );
  }

  @override
  Future<void> cameraSetOffset(String deviceId, int offset) async {
    await _native(
      'setCameraOffset',
      () => bridge.setCameraOffset(deviceId: deviceId, offset: offset),
    );
  }

  @override
  Future<bridge.CameraRecommendedSettings> cameraGetRecommendedSettings(
    String deviceId,
  ) async {
    // Direct passthrough: the Rust bridge returns an empty struct when the
    // vendor SDK doesn't expose a recommendation, so we never need to invent
    // values here. Errors propagate to the caller — silent fallbacks would
    // hide SDK failures.
    return await bridge.apiCameraGetRecommendedSettings(deviceId: deviceId);
  }
}
