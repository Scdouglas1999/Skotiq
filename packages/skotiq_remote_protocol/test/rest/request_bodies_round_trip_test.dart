// Each request class reads back the body it encodes: the client's words and
// the host's are one.

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_remote_protocol/wire.dart';

/// [encoded] read through [read] encodes to the same body.
void expectRoundTrip<T>(
  Map<String, Object?> encoded,
  T Function(RequestBody body) read,
  Map<String, Object?> Function(T value) encode,
) {
  final json = Map<String, dynamic>.from(encoded);
  expect(encode(read(RequestBody(json))), encoded);
}

void main() {
  test('mount bodies', () {
    expectRoundTrip(
      const DeviceCommand('m').toJson(),
      DeviceCommand.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSlewRequest(
        deviceId: 'm',
        ra: 1,
        dec: 2,
        guiderSilentOk: true,
      ).toJson(),
      MountSlewRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSlewAltAzRequest(
        deviceId: 'm',
        altitude: 30,
        azimuth: 180,
        guiderSilentOk: false,
      ).toJson(),
      MountSlewAltAzRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSyncRequest(deviceId: 'm', ra: 3, dec: -4).toJson(),
      MountSyncRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountParkRequest(deviceId: 'm', forSafety: true).toJson(),
      MountParkRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountTrackingRequest(deviceId: 'm', enabled: true).toJson(),
      MountTrackingRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountTrackingRateRequest(deviceId: 'm', rate: 2).toJson(),
      MountTrackingRateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountPulseGuideRequest(
        deviceId: 'm',
        direction: 'north',
        durationMs: 300,
      ).toJson(),
      MountPulseGuideRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountMoveAxisRequest(
        deviceId: 'm',
        axis: 1,
        rate: 0.5,
        rateIndex: 2,
      ).toJson(),
      MountMoveAxisRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSetSiteRequest(
        deviceId: 'm',
        latitudeDeg: 40,
        longitudeDeg: -75,
        elevationM: 100,
      ).toJson(),
      MountSetSiteRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MountSetTimeRequest(
        deviceId: 'm',
        utcUnixSeconds: 1700000000,
        utcOffsetHours: -5,
      ).toJson(),
      MountSetTimeRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('focuser, filter wheel, rotator and dome bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const DevicePositionRequest(deviceId: 'f', position: 5).toJson(),
      DevicePositionRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FocuserMoveRelativeRequest(deviceId: 'f', delta: -20).toJson(),
      FocuserMoveRelativeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const BacklashCalibrationStartRequest(
        deviceId: 'f',
        cameraId: 'c',
        config: '{"steps":3}',
      ).toJson(),
      BacklashCalibrationStartRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const BacklashCalibrationPlanRequest(
        config: '{}',
        centerPosition: 9,
      ).toJson(),
      BacklashCalibrationPlanRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FilterWheelNames(deviceId: 'w', names: ['L', 'R']).toJson(),
      FilterWheelNames.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const FilterWheelByNameRequest(deviceId: 'w', name: 'Ha').toJson(),
      FilterWheelByNameRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorMoveToRequest(deviceId: 'r', angle: 12.5).toJson(),
      RotatorMoveToRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorMoveRelativeRequest(deviceId: 'r', delta: -3).toJson(),
      RotatorMoveRelativeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorReverseRequest(deviceId: 'r', reverse: true).toJson(),
      RotatorReverseRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RotatorSyncRequest(deviceId: 'r', positionAngle: 90).toJson(),
      RotatorSyncRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DomeSlewRequest(deviceId: 'd', azimuth: 270).toJson(),
      DomeSlewRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DomeSyncRequest(deviceId: 'd', enable: false).toJson(),
      DomeSyncRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('camera, mount guard and connect bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const CameraExposeRequest(
        deviceId: 'c',
        exposureTime: 2,
        frameType: 'dark',
        gain: 100,
        offset: 10,
        binX: 2,
        binY: 2,
        x: 0,
        y: 0,
        width: 100,
        height: 50,
      ).toJson(),
      CameraExposeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CameraCoolingRequest(
        deviceId: 'c',
        enabled: true,
        targetTemp: -10,
      ).toJson(),
      CameraCoolingRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CameraGainRequest(deviceId: 'c', gain: 120).toJson(),
      CameraGainRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CameraOffsetRequest(deviceId: 'c', offset: 30).toJson(),
      CameraOffsetRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const RetainedCaptureRequest(deviceId: 'c', location: 'x').toJson(),
      RetainedCaptureRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CameraWarmUpRequest(ratePerMin: 3).toJson(),
      CameraWarmUpRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CameraWarmUpCancelRequest(restorePriorSetting: false).toJson(),
      CameraWarmUpCancelRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const MountGuardSolveRequest(
        deviceId: 'm',
        cameraId: 'c',
        exposureSecs: 4,
      ).toJson(),
      MountGuardSolveRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const MountGuardRecoverySyncRequest(
        deviceId: 'm',
        raHours: 5,
        decDegrees: 20,
      ).toJson(),
      MountGuardRecoverySyncRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DeviceConnectRequest(deviceType: 'mount', deviceId: 'm').toJson(),
      DeviceConnectRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('guiding bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const GuideLockRequest(x: 1, y: 2, exact: true).toJson(),
      GuideLockRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const GuideSettleRequest(pixels: 1.5, time: 10, timeout: 60).toJson(),
      GuideSettleRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const GuideSettleRequest().toJson(),
      GuideSettleRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const GuideDitherRequest(
        amount: 3,
        raOnly: true,
        settle: GuideSettleRequest(pixels: 1, time: 5, timeout: 30),
      ).toJson(),
      GuideDitherRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const GuidePauseRequest(paused: true).toJson(),
      GuidePauseRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const Phd2Endpoint(host: 'h', port: 4401).toJson(),
      Phd2Endpoint.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const Phd2ClearCalibrationRequest(which: 'ra').toJson(),
      Phd2ClearCalibrationRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const Phd2AlgoParamValue(axis: 'dec', name: 'Agg', value: 0.7).toJson(),
      Phd2AlgoParamValue.fromBody,
      (v) => v.toJson(),
    );
  });

  test('sequencer bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const SkipToNodeRequest(nodeId: 'n').toJson(),
      SkipToNodeRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const PluginNodeFinishedRequest(
        nodeId: 'n',
        requestId: 'r',
        success: false,
        message: 'm',
        structuredDetailJson: '{}',
      ).toJson(),
      PluginNodeFinishedRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const SequenceLoadRequest(json: '{}').toJson(),
      SequenceLoadRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const SequencerDevicesRequest(cameraId: 'c', filterNames: ['L']).toJson(),
      SequencerDevicesRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const SequencerPathRequest(path: '/x').toJson(),
      SequencerPathRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const ActiveSequenceRunRequest(
        sequenceRunId: 4,
        imagingSessionId: 5,
      ).toJson(),
      ActiveSequenceRunRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const IntegrationCarryOverRequest(
        carryOver: {
          'M31': {'L': 60.0},
        },
      ).toJson(),
      IntegrationCarryOverRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const CloudMotionUpdate(currentCoverPercent: 30).toJson(),
      CloudMotionUpdate.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const WeatherVerdictUpdate(unsafeOverride: true, advisory: true).toJson(),
      WeatherVerdictUpdate.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const WeatherOperatorClearRequest(
        durationSecs: 600,
        reason: 'r',
      ).toJson(),
      WeatherOperatorClearRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const SkyBrightnessUpdate(mag: 20.5).toJson(),
      SkyBrightnessUpdate.fromBody,
      (v) => v.toJson(),
    );
  });

  test('science, post-session and DepthLock bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const ScienceReprocessRequest(force: true, lightOnly: false).toJson(),
      ScienceReprocessRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const AavsoExportRequest(
        targetStarName: 'SS Cyg',
        filterBand: 'V',
        chartId: 'X1',
      ).toJson(),
      AavsoExportRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const PostSessionSettings(autoIntegrate: false).toJson(),
      PostSessionSettings.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DepthLockPreferencesRequest(
        expectedRevision: 3,
        enabled: true,
        automaticCompletion: false,
      ).toJson(),
      DepthLockPreferencesRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DepthLockPathRequest(path: '/f.fits').toJson(),
      DepthLockPathRequest.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DepthLockFloorRequest(
        referencePath: 'r',
        darkPath: 'd',
        flatPath: 'f',
        scaleArcsec: 2,
      ).toJson(),
      DepthLockFloorRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('push registration and dark-library bodies', () {
    void rt<T>(
      Map<String, Object?> e,
      T Function(RequestBody) r,
      Map<String, Object?> Function(T) enc,
    ) => expectRoundTrip(e, r, enc);
    rt(
      const PushTokenRegistration(
        deviceId: 'd',
        platform: PushPlatform.fcm,
        token: 't',
      ).toJson(),
      PushTokenRegistration.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DarkLibrarySettingsUpdate(temperatureTolerance: 2).toJson(),
      DarkLibrarySettingsUpdate.fromBody,
      (v) => v.toJson(),
    );
    rt(
      const DarkLibraryClearRequest(deleteFiles: true).toJson(),
      DarkLibraryClearRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('switch and cover bodies', () {
    for (final body in [
      const SwitchSetRequest(deviceId: 's', switchId: 2, value: true),
      const SwitchSetRequest(deviceId: 's', switchId: 0, value: 0.5),
    ]) {
      expectRoundTrip(
        body.toJson(),
        SwitchSetRequest.fromBody,
        (v) => v.toJson(),
      );
    }
    expectRoundTrip(
      const CoverBrightnessRequest(deviceId: 'c', brightness: 40).toJson(),
      CoverBrightnessRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const CalibratorOnRequest(deviceId: 'c', brightness: 7).toJson(),
      CalibratorOnRequest.fromBody,
      (v) => v.toJson(),
    );
    expect(
      CalibratorOnRequest.fromBody(
        const RequestBody({'deviceId': 'c'}),
      ).brightness,
      128,
    );
  });

  test('framing and planetarium bodies', () {
    expectRoundTrip(
      const RotateToRequest(angle: 1.5).toJson(),
      RotateToRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FramingTargetRequest(ra: 1.5, dec: 1.5, name: 'x').toJson(),
      FramingTargetRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const SaveFramingRequest(
        ra: 1.5,
        dec: 1.5,
        positionAngle: 1.5,
        name: 'x',
        targetId: 3,
      ).toJson(),
      SaveFramingRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const ObservingListCreateRequest(name: 'x', description: 'x').toJson(),
      ObservingListCreateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const ObservingListDuplicateRequest(sourceId: 3).toJson(),
      ObservingListDuplicateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const ObservingListItemRequest(
        listId: 3,
        objectName: 'x',
        catalogId: 'x',
        objectType: 'x',
        ra: 1.5,
        dec: 1.5,
        magnitude: 1.5,
        sizeArcmin: 1.5,
        notes: 'x',
      ).toJson(),
      ObservingListItemRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const ObservingListItemNotesRequest(itemId: 3, notes: 'x').toJson(),
      ObservingListItemNotesRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('target and co-imaging bodies', () {
    expectRoundTrip(
      const TargetCreateRequest(
        name: 'x',
        catalogId: 'x',
        ra: 1.5,
        dec: 1.5,
        objectType: 'x',
        constellation: 'x',
        magnitude: 1.5,
        sizeArcmin: 1.5,
        positionAngle: 1.5,
        minAltitude: 1.5,
        notes: 'x',
        isFavorite: true,
        priority: 3,
        totalPlannedSubs: 3,
        capturedSubs: 3,
        totalIntegrationSecs: 1.5,
        goalIntegrationSecs: 1.5,
        filterProgress: 'x',
      ).toJson(),
      TargetCreateRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('session ownership bodies', () {
    expectRoundTrip(
      const SessionClaimRequest(clientName: 'x', clientId: 'x').toJson(),
      SessionClaimRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const SessionTakeOverRequest(
        reason: 'x',
        clientName: 'x',
        clientId: 'x',
      ).toJson(),
      SessionTakeOverRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('safety bodies', () {
    expectRoundTrip(
      const SafetyAcknowledgeRequest(
        reason: 'x',
        durationMinutes: 3,
        deviceId: 'x',
      ).toJson(),
      SafetyAcknowledgeRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('transient bodies', () {
    expectRoundTrip(
      const TransientStateUpdate(state: 'x').toJson(),
      TransientStateUpdate.fromBody,
      (v) => v.toJson(),
    );
  });

  test('focus model bodies', () {
    expectRoundTrip(
      const FocusSamplesClearRequest(filter: 'x').toJson(),
      FocusSamplesClearRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('co-imaging bodies', () {
    expectRoundTrip(
      const CoImagingSessionCreateRequest(
        targetName: 'x',
        raDeg: 1.5,
        decDeg: 1.5,
        radiusDeg: 1.5,
        rigId: 'x',
      ).toJson(),
      CoImagingSessionCreateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const AutoBatonRequest(
        latitudeDeg: 1.5,
        longitudeDeg: 1.5,
        altitudeFloorDeg: 1.5,
      ).toJson(),
      AutoBatonRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('focus point body', () {
    expectRoundTrip(
      const FocusPointRequest(
        temperature: 1.5,
        position: 3,
        hfr: 1.5,
        filter: 'x',
      ).toJson(),
      FocusPointRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('dark, flat and defect-map bodies', () {
    expectRoundTrip(
      const DarkRegisterRequest(
        filePath: 'x',
        exposureDuration: 1.5,
        gain: 3,
        offset: 3,
        binX: 3,
        binY: 3,
        sensorTempC: 1.5,
        frameType: 'x',
        frameCount: 3,
        masterPath: 'x',
        width: 3,
        height: 3,
      ).toJson(),
      DarkRegisterRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DarkMatchRequest(
        exposureTime: 1.5,
        gain: 3,
        offset: 3,
        binX: 3,
        binY: 3,
        temperature: 1.5,
      ).toJson(),
      DarkMatchRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FlatMatchRequest(
        filter: 'x',
        gain: 3,
        offset: 3,
        binX: 3,
        binY: 3,
        temperature: 1.5,
      ).toJson(),
      FlatMatchRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DefectMapClearRequest(
        cameraId: 'x',
        width: 3,
        height: 3,
        sensorTemperatureCelsius: 1.5,
      ).toJson(),
      DefectMapClearRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DefectMapRegisterRequest(
        cameraId: 'x',
        width: 3,
        height: 3,
        temperatureBucketDecicelsius: 3,
        defectCount: 3,
        sourceFilePath: 'x',
        bitmap: 'x',
      ).toJson(),
      DefectMapRegisterRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DefectMapBuildRequest(
        cameraId: 'x',
        sensorTemperatureCelsius: 1.5,
        darkFramePaths: ['a'],
        darkFramesDirectory: 'x',
      ).toJson(),
      DefectMapBuildRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('plate-solve and calibrate-file bodies', () {
    expectRoundTrip(
      const PlateSolveRequest(
        imagePath: 'x',
        ra: 1.5,
        dec: 1.5,
        fov: 1.5,
        timeoutSeconds: 3,
      ).toJson(),
      PlateSolveRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const PlateSolverVerifyRequest(executablePath: 'x').toJson(),
      PlateSolverVerifyRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const PlateSolverConfigUpdate(
        astapPath: 'x',
        astrometryPath: 'x',
        catalogPath: 'x',
        solverChoice: 'x',
      ).toJson(),
      PlateSolverConfigUpdate.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const CalibrateFileRequest(
        lightPath: 'x',
        darkPath: 'x',
        flatPath: 'x',
        biasPath: 'x',
        outputPath: 'x',
      ).toJson(),
      CalibrateFileRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('catalog, delivery and folder bodies', () {
    expectRoundTrip(
      const CatalogDownloadRequest(name: 'x').toJson(),
      CatalogDownloadRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DeliveryAcknowledgement(
        peerId: 'x',
        artifactId: 'x',
        checksum: 'x',
      ).toJson(),
      DeliveryAcknowledgement.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const DirectoryCheckRequest(
        path: 'x',
        mustExist: true,
        mustBeWritable: true,
        create: true,
      ).toJson(),
      DirectoryCheckRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test(
    'switch, token, session-end, flat-history and transient-settings bodies',
    () {
      expectRoundTrip(
        const EnabledUpdate(enabled: true).toJson(),
        EnabledUpdate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const SequenceDuplicateRequest(newName: 'x').toJson(),
        SequenceDuplicateRequest.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const SequenceDuplicateRequest(name: 'x').toJson(),
        SequenceDuplicateRequest.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const AnalyticsSessionEnd(status: 'x').toJson(),
        AnalyticsSessionEnd.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const FlatHistoryRecord(
          filter: 'x',
          exposureDuration: 1.5,
          adu: 3,
          histogramTarget: 1.5,
          gain: 3,
          binning: 3,
          panelBrightness: 3,
          skyAduRate: 1.5,
          twilightPhase: 'x',
          equipmentProfileId: 3,
        ).toJson(),
        FlatHistoryRecord.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const EndOfNightImagingEnded(reason: 'x').toJson(),
        EndOfNightImagingEnded.fromBody,
        (v) => v.toJson(),
      );
    },
  );

  test('push token removal body', () {
    expectRoundTrip(
      const PushTokenRemoval(deviceId: 'x', token: 'x').toJson(),
      PushTokenRemoval.fromBody,
      (v) => v.toJson(),
    );
  });

  test('transient settings body', () {
    expectRoundTrip(
      const TransientSettingsUpdate(
        enabledSources: ['a'],
        typesToMonitor: ['a'],
        magnitudeThreshold: 1.5,
        autoQueueMagnitude: 1.5,
        notifyOnNew: true,
        autoQueueBright: true,
      ).toJson(),
      TransientSettingsUpdate.fromBody,
      (v) => v.toJson(),
    );
  });

  test('polar-alignment and mosaic-join bodies', () {
    expectRoundTrip(
      const PolarAlignmentStartRequest(
        exposureTime: 1.5,
        stepSize: 1.5,
        binning: 3,
        isNorth: true,
        manualRotation: true,
        rotateEast: true,
        gain: 3,
        offset: 3,
        solveTimeout: 1.5,
        startFromCurrent: true,
        autoCompleteThreshold: 1.5,
      ).toJson(),
      PolarAlignmentStartRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const AllSkyPolarAlignmentStartRequest(
        exposureTime: 1.5,
        solveTimeout: 1.5,
        binning: 3,
        isNorth: true,
        acceptanceThresholdArcsec: 1.5,
        iterationCadenceSecs: 1.5,
        gain: 3,
        offset: 3,
      ).toJson(),
      AllSkyPolarAlignmentStartRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const MosaicJoinRequest(hubMosaicId: 'x').toJson(),
      MosaicJoinRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test(
    'observing-log, journal, sequence-tag, node-order and library-match bodies',
    () {
      expectRoundTrip(
        ObservationLogCreate(
          timestamp: DateTime.utc(2026, 12, 2, 3, 4, 5),
          objectName: 'x',
          ra: 1.5,
          dec: 1.5,
          objectType: 'x',
          catalogId: 'x',
          altitude: 1.5,
          azimuth: 1.5,
          notes: 'x',
          rating: 3,
          equipmentProfileId: 3,
          seeingConditions: 'x',
          transparency: 'x',
          locationName: 'x',
          latitude: 1.5,
          longitude: 1.5,
        ).toJson(),
        ObservationLogCreate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const JournalNoteCreate(
          targetId: 'x',
          sequenceRunId: 3,
          body: 'x',
          title: 'x',
          tags: ['a'],
          attachments: ['a'],
          sentiment: 'x',
        ).toJson(),
        JournalNoteCreate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const SequenceTagsUpdate(tags: ['a']).toJson(),
        SequenceTagsUpdate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const NodeOrderUpdate(nodeIds: ['a']).toJson(),
        NodeOrderUpdate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const CalibrationLibraryMatchRequest(
          cameraId: 'x',
          gain: 3,
          offset: 3,
          exposureSeconds: 1.5,
          temperature: 1.5,
          filter: 'x',
          binX: 3,
          binY: 3,
          opticalTrainId: 'x',
          sensorWidth: 3,
          sensorHeight: 3,
          readoutMode: 'x',
        ).toJson(),
        CalibrationLibraryMatchRequest.fromBody,
        (v) => v.toJson(),
      );
    },
  );

  test('target-constraint switch body', () {
    expectRoundTrip(
      const TargetConstraintEnabledUpdate(id: 3, enabled: true).toJson(),
      TargetConstraintEnabledUpdate.fromBody,
      (v) => v.toJson(),
    );
  });

  test('collaboration preview and hand-off bodies', () {
    expectRoundTrip(
      const CollaborationPreviewUpdate(preview: {'k': 1}).toJson(),
      CollaborationPreviewUpdate.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const SessionHandoffUpdate(handoff: {'k': 1}).toJson(),
      SessionHandoffUpdate.fromBody,
      (v) => v.toJson(),
    );
  });

  test('load-and-start, checkpoint-resume and backup bodies', () {
    expectRoundTrip(
      const SequenceLoadAndStartRequest(sequenceId: 3).toJson(),
      SequenceLoadAndStartRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const CheckpointResumeRequest(start: true).toJson(),
      CheckpointResumeRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const BackupCreateRequest(customPath: 'x', autoSave: true).toJson(),
      BackupCreateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const BackupRestoreRequest(id: 'x', mode: 'x').toJson(),
      BackupRestoreRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('a sequence copy reads name only when newName is absent', () {
    final named = SequenceDuplicateRequest.fromBody(
      const RequestBody({'newName': 'A', 'name': 5}),
    );
    expect(named.newName, 'A');
    expect(named.name, isNull);
    expect(
      SequenceDuplicateRequest.fromBody(const RequestBody({'name': 'B'})).name,
      'B',
    );
  });

  test(
    'predictive-focus config, end-of-night start and update-channel bodies',
    () {
      expectRoundTrip(
        const PredictiveAfConfigUpdate(
          enabled: true,
          minSamplesForTrust: 5,
          highConfidenceThreshold: 0.8,
          lowConfidenceThreshold: 0.4,
          minCorrectionFactor: 0.5,
          driftThresholdSteps: 100,
          driftRunsBeforeWarn: 3,
        ).toJson(),
        PredictiveAfConfigUpdate.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const EndOfNightStartRequest(retake: true).toJson(),
        EndOfNightStartRequest.fromBody,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        const UpdateChannelRequest(channel: 'beta').toJson(),
        UpdateChannelRequest.fromBody,
        (v) => v.toJson(),
      );
    },
  );

  test('a low threshold above the high one is refused before later fields', () {
    expect(
      () => PredictiveAfConfigUpdate.fromBody(
        const RequestBody({
          'highConfidenceThreshold': 0.6,
          'lowConfidenceThreshold': 0.8,
        }),
      ),
      throwsA(
        isA<BadRequestError>().having(
          (e) => e.field,
          'field',
          'lowConfidenceThreshold',
        ),
      ),
    );
  });

  test('a refused field is a BadRequestError naming it', () {
    expect(
      () => MountPulseGuideRequest.fromBody(
        const RequestBody({'deviceId': 'm', 'direction': 'up'}),
      ),
      throwsA(
        isA<BadRequestError>().having((e) => e.field, 'field', 'direction'),
      ),
    );
  });

  test('collaboration bodies', () {
    for (final body in [
      const CollaborationJoinRequest(viewerId: 'v', name: 'Ann'),
      const CollaborationJoinRequest(name: 'Ann'),
    ]) {
      expectRoundTrip(
        body.toJson(),
        CollaborationJoinRequest.fromBody,
        (v) => v.toJson(),
      );
    }
    expectRoundTrip(
      const CollaborationLeaveRequest(viewerId: 'v').toJson(),
      CollaborationLeaveRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const CollaborationChatRequest(
        viewerId: 'v',
        viewerName: 'Ann',
        message: 'hi',
      ).toJson(),
      CollaborationChatRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const CollaborationAnnotationRequest(
        annotationId: 'a',
        kind: 'roi',
        payload: {'x': 1},
      ).toJson(),
      CollaborationAnnotationRequest.fromBody,
      (v) => v.toJson(),
    );
    expect(
      CollaborationJoinRequest.fromBody(
        const RequestBody({'viewerId': '  ', 'name': ' Ann '}),
      ).toJson(),
      {'name': 'Ann'},
    );
  });

  test('dark library bodies', () {
    const group = DarkGroupFields(
      exposureTime: 300,
      gain: 100,
      offset: 10,
      binX: 1,
      binY: 1,
      frameType: 'bias',
    );
    for (final body in [
      const CreateMasterDarkRequest(group: group, outputPath: '/m/d.fits'),
      const CreateMasterDarkRequest(
        group: group,
        outputPath: '/m/d.fits',
        framePaths: ['/a.fits', '/b.fits'],
      ),
    ]) {
      expectRoundTrip(
        body.toJson(),
        CreateMasterDarkRequest.fromBody,
        (v) => v.toJson(),
      );
    }
    expectRoundTrip(
      const DeleteDarkGroupRequest(group: group, deleteFiles: true).toJson(),
      DeleteDarkGroupRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FindMatchingDarkRequest(
        exposureDuration: 120,
        gain: 0,
        binX: 2,
        binY: 2,
        sensorTempC: -10,
        tolerances: DarkMatchTolerancesFields(
          exposureSecondsRatio: 0.1,
          temperatureCelsius: 2,
        ),
      ).toJson(),
      FindMatchingDarkRequest.fromBody,
      (v) => v.toJson(),
    );
    expect(
      () => DarkGroupFields.fromBody(
        const RequestBody({
          'exposureTime': 1,
          'binX': 1,
          'binY': 1,
          'frameType': 'flat',
        }),
      ),
      throwsA(
        isA<BadRequestError>().having((e) => e.field, 'field', 'frameType'),
      ),
    );
  });

  test('flat wizard bodies', () {
    const capture = FlatCaptureFields(binX: 2, binY: 1, gain: 100, offset: 10);
    expectRoundTrip(
      const FlatCalibrateRequest(
        deviceId: 'c',
        filter: 'L',
        targetAdu: 30000,
        maxIterations: 5,
        capture: capture,
      ).toJson(),
      FlatCalibrateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FlatCalibrateMultiRequest(
        deviceId: 'c',
        filters: ['L', 'R'],
        targetAdu: 30000,
        tolerance: 5,
      ).toJson(),
      FlatCalibrateMultiRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FlatQuickCalibrateRequest(
        deviceId: 'c',
        filter: 'L',
        capture: capture,
      ).toJson(),
      FlatQuickCalibrateRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FlatSequenceRequest(
        calibrations: [
          FlatCalibrationEntry(
            filter: 'L',
            exposure: 1.5,
            adu: 30000,
            success: true,
            iterations: 4,
          ),
          FlatCalibrationEntry(
            filter: 'R',
            exposure: 2,
            adu: 0,
            success: false,
            errorMessage: 'too dim',
          ),
        ],
        framesPerFilter: 20,
        sequenceName: 'Flats',
        binX: 2,
        binY: 2,
        gain: 0,
        onlySuccessful: true,
      ).toJson(),
      FlatSequenceRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('scheduler bodies', () {
    expectRoundTrip(
      const SchedulerControlRequest(
        action: 'start',
        confirmWarnings: true,
      ).toJson(),
      SchedulerControlRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const SchedulerConfigUpdate(
        hysteresisRatio: 1.2,
        minAltitudeDegrees: 25,
        weights: SchedulerWeightsFields(
          altitude: 1,
          meridian: 0.5,
          moon: 2,
          timeRemaining: 1,
          filterCoverage: 0,
          userPriority: 3,
        ),
      ).toJson(),
      SchedulerConfigUpdate.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const OptimizeTargetsRequest(
        targetIds: [3, 1],
        strategy: 'altitude',
        minAltitude: 20,
      ).toJson(),
      OptimizeTargetsRequest.fromBody,
      (v) => v.toJson(),
    );
    for (final body in [
      const SchedulerTargetRemoval.one(4),
      const SchedulerTargetRemoval.all(),
    ]) {
      expectRoundTrip(
        body.toJson(),
        SchedulerTargetRemoval.fromBody,
        (v) => v.toJson(),
      );
    }
  });

  test('live stacking bodies', () {
    expectRoundTrip(
      const LiveStackAddFrameRequest('/f/a.fits').toJson(),
      LiveStackAddFrameRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const LiveStackSaveMasterRequest(filterKey: 'Ha').toJson(),
      LiveStackSaveMasterRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const LiveStackSlotRequest(filterKey: 'Ha').toJson(),
      LiveStackSlotRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const LiveStackFramesRequest(imagePaths: ['/a.fits', '/b.fits']).toJson(),
      LiveStackFramesRequest.fromBody,
      (v) => v.toJson(),
    );
    expect(
      LiveStackSlotRequest.fromBody(
        const RequestBody({'filterKey': '—'}),
      ).filterKey,
      isNull,
    );
  });

  test('atlas region body', () {
    for (final body in [
      const AtlasRegionCreateRequest(
        name: 'M31',
        centerRaDeg: 10.7,
        centerDecDeg: 41.3,
        radiusDeg: 2,
      ),
      const AtlasRegionCreateRequest(
        name: 'M31',
        centerRaDeg: 10.7,
        centerDecDeg: 41.3,
        radiusDeg: 2,
        kind: 'target',
        targetId: 9,
      ),
    ]) {
      expectRoundTrip(
        body.toJson(),
        AtlasRegionCreateRequest.fromBody,
        (v) => v.toJson(),
      );
    }
  });

  test('sequencer flip, editor and start bodies', () {
    expectRoundTrip(
      const MeridianFlipRequest(
        mountId: 'm',
        cameraId: 'c',
        targetName: 'M31',
        targetRaHours: 0.7,
        targetDecDegrees: 41.2,
        pauseGuiding: false,
        autoCenter: true,
        refocusAfter: true,
        resumeGuiding: false,
        settleTimeSecs: 5,
      ).toJson(),
      MeridianFlipRequest.fromBody,
      (v) => v.toJson(),
    );
    for (final body in [
      const EditorSequenceUpdate(
        sequence: {'name': 'Plan'},
        databaseId: 4,
        isDirty: true,
      ),
      const EditorSequenceUpdate(open: false),
    ]) {
      expectRoundTrip(
        body.toJson(),
        EditorSequenceUpdate.fromBody,
        (v) => v.toJson(),
      );
    }
    expectRoundTrip(
      const SequencerStartRequest(
        handoffDecisions: {4: 'resume'},
        ignoreUnavailableHistory: true,
      ).toJson(),
      (b) => SequencerStartRequest.fromBody(b, decisions: {'resume'}),
      (v) => v.toJson(),
    );
  });

  test('profile save and reorder bodies', () {
    for (final body in [
      const ProfileSaveRequest(profile: {'id': '3', 'name': 'Rig'}),
      const ProfileSaveRequest(
        profile: {'id': '3', 'name': 'Rig'},
        fields: ['name'],
      ),
    ]) {
      expectRoundTrip(
        body.toJson(),
        ProfileSaveRequest.fromBody,
        (v) => v.toJson(),
      );
    }
    expectRoundTrip(
      const ProfileReorderRequest([3, 1, 2]).toJson(),
      ProfileReorderRequest.fromBody,
      (v) => v.toJson(),
    );
  });

  test('session create body', () {
    for (final body in [
      const SessionCreateRequest(name: 'Night'),
      const SessionCreateRequest(profileId: 1, targetId: 2, sequenceId: 3),
    ]) {
      expectRoundTrip(
        body.toJson(),
        SessionCreateRequest.fromBody,
        (v) => v.toJson(),
      );
    }
  });

  test('report, key, transport, pairing, science and first-light bodies', () {
    expectRoundTrip(
      const RuntimeReportRequest(
        channel: 'centeringResult',
        origin: 'linux',
        value: {'a': 1},
      ).toJson(),
      RuntimeReportRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const TnsApiKeyUpdate(apiKey: 'k').toJson(),
      TnsApiKeyUpdate.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const NotificationTransportUpdate(
        config: {'host': 'h'},
        secrets: {'password': 'p'},
      ).toJson(),
      NotificationTransportUpdate.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const PairingVerifyRequest(
        code: 'ABC',
        client: PairingClientFields(
          deviceId: 'd',
          deviceName: 'n',
          deviceType: 'mobile',
          requestedScope: 'view',
        ),
      ).toJson(),
      PairingVerifyRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const PairingClientFields(deviceId: 'd').toJson(),
      PairingClientFields.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const ScienceBundleRequest(
        spatialVersions: {
          'psfTiles': {'1': 'v'},
        },
      ).toJson(),
      ScienceBundleRequest.fromBody,
      (v) => v.toJson(),
    );
    expectRoundTrip(
      const FirstLightAavsoExportRequest(
        magZeroPoint: 21.5,
        standardBand: 'V',
      ).toJson(),
      FirstLightAavsoExportRequest.fromBody,
      (v) => v.toJson(),
    );
  });
}
