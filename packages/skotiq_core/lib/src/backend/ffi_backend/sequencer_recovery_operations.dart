part of '../ffi_backend.dart';

mixin _FfiSequencerRecoveryOperations on _FfiBackendBase {
  @override
  Future<void> sequencerStart() async {
    await _native('sequencerStart', () => bridge.apiSequencerStart());
  }

  @override
  Future<void> sequencerStop({String? origin}) async {
    await _native(
      'sequencerStop',
      () => bridge.apiSequencerStop(origin: origin),
    );
  }

  @override
  Future<void> sequencerPause({String? origin}) async {
    await _native(
      'sequencerPause',
      () => bridge.apiSequencerPause(origin: origin),
    );
  }

  @override
  Future<void> sequencerHoldForAction({
    String holder = hostActionHolder,
  }) async {
    await _native(
      'sequencerHoldForAction',
      () => bridge.apiSequencerHoldForAction(holder: holder),
    );
  }

  @override
  Future<void> sequencerResume() async {
    await _native('sequencerResume', () => bridge.apiSequencerResume());
  }

  @override
  Future<bool> sequencerEndActionHold({
    String holder = hostActionHolder,
  }) async {
    try {
      return await _native(
        'sequencerEndActionHold',
        () => bridge.apiSequencerEndActionHold(holder: holder),
      );
    } on bridge.SkotiqError catch (e) {
      if (e.kind != bridge.ErrorKind.runStillPaused) rethrow;
      throw RunStillPaused(e.message);
    }
  }

  @override
  Future<bool> sequencerReleaseActionHold({
    String holder = hostActionHolder,
  }) async {
    return _native(
      'sequencerReleaseActionHold',
      () => bridge.apiSequencerReleaseActionHold(holder: holder),
    );
  }

  @override
  Future<void> sequencerSkip() async {
    await _native('sequencerSkip', () => bridge.apiSequencerSkip());
  }

  @override
  Future<void> sequencerSkipToNode(String nodeId) async {
    // Routes to the new `api_sequencer_skip_to_node` FRB
    // binding; preceding siblings of `nodeId` are marked Skipped and the
    // executor jumps forward on its next tree-walk step.
    await _native(
      'sequencerSkipToNode',
      () => bridge.apiSequencerSkipToNode(nodeId: nodeId),
    );
  }

  @override
  Future<void> sequencerPluginNodeFinished({
    required String nodeId,
    required String requestId,
    required bool success,
    String? message,
    String? structuredDetailJson,
  }) async {
    // Routes to `api_sequencer_plugin_node_finished`,
    // which resolves the matching pending oneshot inside the Rust
    // executor. The awaiting `PluginNodeInstruction::execute` returns
    // Success / Failure based on `success`.
    await _native(
      'sequencerPluginNodeFinished',
      () => bridge.apiSequencerPluginNodeFinished(
        nodeId: nodeId,
        requestId: requestId,
        success: success,
        message: message,
        structuredDetailJson: structuredDetailJson,
      ),
    );
  }

  @override
  Future<void> sequencerReset() async {
    await _native('sequencerReset', () => bridge.apiSequencerReset());
  }

  @override
  Future<void> sequencerLoadJson(String json) async {
    await _native(
      'sequencerLoadJson',
      () => bridge.apiSequencerLoadJson(json: json),
    );
  }

  @override
  Future<void> sequencerSetDevices({
    String? cameraId,
    String? mountId,
    String? focuserId,
    String? filterwheelId,
    String? rotatorId,
    List<String>? filterNames,
  }) async {
    await _native(
      'sequencerSetDevices',
      () => bridge.apiSequencerSetDevices(
        devices: bridge.AssignedDevices(
          cameraId: cameraId,
          mountId: mountId,
          focuserId: focuserId,
          filterwheelId: filterwheelId,
          rotatorId: rotatorId,
        ),
        filterNames: filterNames,
      ),
    );
  }

  @override
  Future<void> sequencerApplyRunConfig(String runConfigJson) async {
    await _native(
      'sequencerApplyRunConfig',
      () => bridge.apiSequencerApplyRunConfig(configJson: runConfigJson),
    );
  }

  @override
  Future<void> sequencerSetSavePath(String? path) async {
    await _native(
      'sequencerSetSavePath',
      () => bridge.apiSequencerSetSavePath(path: path),
    );
  }

  @override
  Future<void> sequencerSetActiveSequenceRunId(
    int? sequenceRunId, {
    int? imagingSessionId,
  }) async {
    await _native(
      'sequencerSetActiveSequenceRunId',
      () => bridge.apiSequencerSetActiveSequenceRunId(
        sequenceRunId: sequenceRunId,
        imagingSessionId: imagingSessionId,
      ),
    );
  }

  @override
  Future<void> sequencerUpdatePendingIntegrationCarryOver(
    Map<String, Map<String, double>> carryOver,
  ) async {
    // Staged on the executor's RuntimeConfig; consumed once
    // when the spawned executor task is created at the top of start().
    await _native(
      'sequencerUpdatePendingIntegrationCarryOver',
      () => bridge.apiSequencerUpdatePendingIntegrationCarryOver(
        carryOver: carryOver,
      ),
    );
  }

  @override
  Future<void> sequencerUpdateCloudMotion({
    double? currentCoverPercent,
    double? predictedArrivalMinutes,
    double? predictedOpeningMinutes,
    double? predictedOpeningDurationSecs,
    double? predictedClearSkyAlt,
    double? predictedClearSkyAz,
  }) async {
    // Push the cloud-motion analyzer reading into the
    // Rust trigger state. Drives the CloudArrivingIn / CloudOpeningIn /
    // CloudCoverThreshold triggers in the live executor.
    await bridge.apiSequencerUpdateCloudMotion(
      currentCoverPercent: currentCoverPercent,
      predictedArrivalMinutes: predictedArrivalMinutes,
      predictedOpeningMinutes: predictedOpeningMinutes,
      predictedOpeningDurationSecs: predictedOpeningDurationSecs,
      predictedClearSkyAlt: predictedClearSkyAlt,
      predictedClearSkyAz: predictedClearSkyAz,
    );
  }

  @override
  Future<void> sequencerUpdateWeatherVerdict({
    bool? unsafeOverride,
    bool advisory = false,
  }) async {
    // The in-sequencer WeatherUnsafe trigger folds this OR-of-unsafe with the
    // hardware reading, so a rig without a safety device still reacts.
    await bridge.apiSequencerUpdateWeatherVerdict(
      unsafeOverride: unsafeOverride,
      advisory: advisory,
    );
  }

  @override
  Future<void> sequencerSetWeatherOperatorClear({
    required int durationSecs,
    required String reason,
  }) async {
    await bridge.apiSequencerSetWeatherOperatorClear(
      durationSecs: durationSecs,
      reason: reason,
    );
  }

  @override
  Future<String?> sequencerGetCloudMotionJson() async {
    // JSON-serialised cloud-motion snapshot for the run
    // dashboard. Returns null until the first push has been received.
    return await bridge.apiSequencerGetCloudMotionJson();
  }

  @override
  Future<void> sequencerUpdateConditionsScore(ConditionsScore? score) async {
    final weights = score?.weights ?? const ConditionsScoreWeights();
    final generatedAt = score?.generatedAt.toUtc() ?? DateTime.now().toUtc();
    await bridge.apiSequencerUpdateConditionsScore(
      score: score?.score,
      transparencyScore: score?.transparencyScore,
      seeingScore: score?.seeingScore,
      cloudScore: score?.cloudScore,
      windScore: score?.windScore,
      transparencyWeight: weights.transparencyWeight,
      seeingWeight: weights.seeingWeight,
      cloudWeight: weights.cloudWeight,
      windWeight: weights.windWeight,
      generatedUnixSecs: generatedAt.millisecondsSinceEpoch ~/ 1000,
    );
  }

  @override
  Future<AdaptiveSwapSnapshot?> sequencerGetAdaptiveSwapSnapshot() async {
    final raw = await bridge.apiSequencerGetAdaptiveSwapJson();
    return AdaptiveSwapSnapshot.decodeSnapshotJson(raw);
  }

  @override
  Future<void> sequencerUpdateSkyBrightness({required double? mag}) async {
    await bridge.apiSequencerUpdateSkyBrightness(mag: mag);
  }

  // Recovery mode
  //
  // The Rust bridge exposes:
  //   * `sequencer_recovery_try_now()` -> Result<(), SkotiqError>
  //   * `sequencer_recovery_abort()`   -> Result<(), SkotiqError>
  //   * `sequencer_update_recovery_config(update)` -> Result<(), …>
  //   * `sequencer_get_current_recovery_json()` -> Result<Option<String>, …>
  //   * `sequencer_get_recovery_history_json()` -> Result<String, …>
  //
  // These are reachable via the typed FRB-generated `bridge.apiSequencer*`
  // wrappers (a later migration replaced the dynamic-dispatch shims).

  @override
  Future<void> recoveryTryNow() async {
    await bridge.apiSequencerRecoveryTryNow();
  }

  @override
  Future<void> recoveryAbort() async {
    await bridge.apiSequencerRecoveryAbort();
  }

  @override
  Future<String?> getCurrentRecoveryJson() async {
    return await bridge.apiSequencerGetCurrentRecoveryJson();
  }

  @override
  Future<String> getRecoveryHistoryJson() async {
    return await bridge.apiSequencerGetRecoveryHistoryJson();
  }

  @override
  Future<SequencerStatus> sequencerGetStatus() async {
    final status = await _native(
      'sequencerGetStatus',
      () => bridge.apiSequencerGetState(),
    );
    return SequencerStatus(
      state: status.state,
      currentNodeId: status.currentNodeId,
      currentNodeName: status.currentNodeName,
      progress: sequencerProgressFraction(
        state: status.state,
        completedExposures: status.completedExposures,
        totalExposures: status.totalExposures,
      ),
      message: status.message,
      heldByAction: status.heldByAction,
    );
  }

  @override
  Future<void> sequencerSetCheckpointDir(String path) async {
    await _native(
      'sequencerSetCheckpointDir',
      () => bridge.apiSequencerSetCheckpointDir(path: path),
    );
  }

  @override
  Future<bool> hasCheckpoint() async {
    return await _native(
      'sequencerHasCheckpoint',
      () => bridge.apiSequencerHasCheckpoint(),
    );
  }

  @override
  Future<CheckpointInfo?> getCheckpointInfo() async {
    final info = await _native(
      'sequencerGetCheckpointInfo',
      () => bridge.apiSequencerGetCheckpointInfo(),
    );
    if (info == null) return null;

    return CheckpointInfo(
      sequenceName: info.sequenceName,
      timestamp: DateTime.parse(info.timestamp),
      completedExposures: info.completedExposures,
      completedIntegrationSecs: info.completedIntegrationSecs,
      canResume: info.canResume,
      ageSeconds: info.ageSeconds.toInt(),
      ended: info.ended,
      framesDoneByStep: info.framesDoneByStep,
      filterFramesDoneByStep: info.filterFramesDoneByStep,
      sequenceRunId: info.sequenceRunId?.toInt(),
      imagingSessionId: info.imagingSessionId?.toInt(),
      kind: CheckpointRunKind.fromWire(info.kind),
    );
  }

  @override
  Future<void> resumeFromCheckpoint() async {
    await _native(
      'sequencerResumeFromCheckpoint',
      () => bridge.apiSequencerResumeFromCheckpoint(),
    );
  }

  @override
  Future<void> sequencerRequestMeridianFlip() async {
    await _native(
      'sequencerRequestMeridianFlip',
      () => bridge.apiSequencerRequestMeridianFlip(),
    );
  }

  @override
  Future<void> performMeridianFlip({
    required String mountId,
    String? cameraId,
    String? focuserId,
    String? coverCalibratorId,
    required String targetName,
    required double targetRaHours,
    required double targetDecDegrees,
    required bool pauseGuiding,
    required bool autoCenter,
    required bool refocusAfter,
    required bool resumeGuiding,
    required double settleTimeSecs,
  }) async {
    await _native(
      'performMeridianFlip',
      () => bridge.apiPerformMeridianFlip(
        devices: bridge.AssignedDevices(
          mountId: mountId,
          cameraId: cameraId,
          focuserId: focuserId,
          coverCalibratorId: coverCalibratorId,
        ),
        targetName: targetName,
        targetRaHours: targetRaHours,
        targetDecDegrees: targetDecDegrees,
        pauseGuiding: pauseGuiding,
        autoCenter: autoCenter,
        refocusAfter: refocusAfter,
        resumeGuiding: resumeGuiding,
        settleTimeSecs: settleTimeSecs,
      ),
    );
  }

  @override
  Future<void> discardCheckpoint() async {
    await _native(
      'sequencerDiscardCheckpoint',
      () => bridge.apiSequencerClearCheckpoint(),
    );
  }

  @override
  Future<void> saveCheckpoint() async {
    await _native(
      'sequencerSaveCheckpoint',
      () => bridge.apiSequencerSaveCheckpoint(),
    );
  }

  @override
  Future<DeviceLossOutcome> sequencerDeviceLost(String deviceType) async {
    final loss = await _native(
      'sequencerDeviceLost',
      () => bridge.apiSequencerDeviceLost(deviceType: deviceType),
    );
    return (checkpointError: loss.checkpointError, pauseError: loss.pauseError);
  }

  @override
  Future<bool> sequencerDeviceBack(String deviceType) => _native(
    'sequencerDeviceBack',
    () => bridge.apiSequencerDeviceBack(deviceType: deviceType),
  );

  @override
  // Shared TLS-only lookup for GUI and headless location discovery.
  Future<LocationSettings> getLocationFromInternet() => IpGeolocation.fetch();
}
