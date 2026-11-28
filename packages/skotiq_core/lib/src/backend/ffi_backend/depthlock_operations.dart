part of '../ffi_backend.dart';

/// DepthLock over the FFI bridge.
///
/// The native side owns the goal store and the verdict; this mixin only
/// translates. Revisions and counters cross the bridge as `BigInt`/
/// `PlatformInt64` and become plain `int` here so no UI or wire code ever
/// sees a bridge-only numeric type.
///
/// Native refusals arrive as `SkotiqError.operationFailed(reason)` and are
/// deliberately not caught: the reason is written for the operator and every
/// layer above shows it verbatim.
mixin _FfiDepthLockOperations on _FfiBackendBase {
  @override
  Future<DepthLockStatus> depthLockStatus() async {
    final status = await _native(
      'apiDepthlockStatus',
      () => bridge.apiDepthlockStatus(),
    );
    return _fromBridgeDepthLockStatus(status);
  }

  @override
  Future<List<DepthLockGoal>> listDepthLockGoals() async {
    final goals = await _native(
      'apiDepthlockListGoals',
      () => bridge.apiDepthlockListGoals(),
    );
    return goals.map(_fromBridgeDepthGoal).toList(growable: false);
  }

  @override
  Future<DepthLockGoal> getDepthLockGoal(String goalId) async {
    final goal = await _native(
      'apiDepthlockGetGoal',
      () => bridge.apiDepthlockGetGoal(goalId: goalId),
    );
    return _fromBridgeDepthGoal(goal);
  }

  @override
  Future<DepthLockGoal> createDepthLockGoal(
    DepthLockGoalDefinition definition, {
    String? goalId,
  }) async {
    // The native contract reads an empty id as "generate one" rather than
    // taking an option, so a null id becomes the empty string here.
    final goal = await _native(
      'apiDepthlockCreateGoal',
      () => bridge.apiDepthlockCreateGoal(
        goalId: goalId ?? '',
        definition: _toBridgeDepthGoalDefinition(definition),
      ),
    );
    return _fromBridgeDepthGoal(goal);
  }

  @override
  Future<DepthLockGoal> reviseDepthLockGoal({
    required String goalId,
    required int expectedRevision,
    required DepthLockGoalDefinition definition,
  }) async {
    final String previous = (await getDepthLockGoal(
      goalId,
    )).definition.referencePath;
    final goal = await _native(
      'apiDepthlockReviseGoal',
      () => bridge.apiDepthlockReviseGoal(
        goalId: goalId,
        expectedRevision: BigInt.from(expectedRevision),
        definition: _toBridgeDepthGoalDefinition(definition),
      ),
    );
    await _releaseReferenceCopy(previous);
    return _fromBridgeDepthGoal(goal);
  }

  /// Deletes the live-view copy a goal was anchored on once no goal names it.
  /// Every removal and revision on this host passes here, whichever client
  /// asked for it.
  Future<void> _releaseReferenceCopy(String path) async {
    final goals = await listDepthLockGoals();
    await releaseDepthLockReferenceCopies(
      folder: await resolveSkotiqDepthLockReferencesDirectory(),
      released: [path],
      stillNamed: [for (final goal in goals) goal.definition.referencePath],
    );
  }

  @override
  Future<DepthLockGoal> setDepthLockGoalPreferences({
    required String goalId,
    required int expectedRevision,
    required bool enabled,
    required bool automaticCompletion,
  }) async {
    final goal = await _native(
      'apiDepthlockSetGoalPreferences',
      () => bridge.apiDepthlockSetGoalPreferences(
        goalId: goalId,
        expectedRevision: BigInt.from(expectedRevision),
        enabled: enabled,
        automaticCompletion: automaticCompletion,
      ),
    );
    return _fromBridgeDepthGoal(goal);
  }

  @override
  Future<void> removeDepthLockGoal({
    required String goalId,
    required int expectedRevision,
  }) async {
    final String reference = (await getDepthLockGoal(
      goalId,
    )).definition.referencePath;
    await _native(
      'apiDepthlockRemoveGoal',
      () => bridge.apiDepthlockRemoveGoal(
        goalId: goalId,
        expectedRevision: BigInt.from(expectedRevision),
      ),
    );
    await _releaseReferenceCopy(reference);
  }

  @override
  Future<DepthLockReferenceInfo> inspectDepthLockReference(String path) async {
    final info = await _native(
      'apiDepthlockInspectReference',
      () => bridge.apiDepthlockInspectReference(path: path),
    );
    return _fromBridgeDepthReferenceInfo(info);
  }

  @override
  Future<List<DepthLockCurvePoint>> depthLockGoalCurve(
    String goalId, {
    int maxPoints = 60,
  }) async {
    final points = await _native(
      'apiDepthlockGoalCurve',
      () => bridge.apiDepthlockGoalCurve(goalId: goalId, maxPoints: maxPoints),
    );
    return points.map(_fromBridgeDepthCurvePoint).toList(growable: false);
  }

  @override
  Future<DepthLockFloorSuggestion> suggestDepthLockFloor({
    required String referencePath,
    required String darkPath,
    required String flatPath,
    required double scaleArcsec,
    double? pixelScaleArcsec,
  }) async {
    final suggestion = await _native(
      'apiDepthlockSuggestFloor',
      () => bridge.apiDepthlockSuggestFloor(
        referencePath: referencePath,
        darkPath: darkPath,
        flatPath: flatPath,
        scaleArcsec: scaleArcsec,
        pixelScaleArcsec: pixelScaleArcsec,
      ),
    );
    return _fromBridgeDepthFloorSuggestion(suggestion);
  }

  @override
  Future<SkyRectangle> depthLockSkyRectangle({
    required ReferenceGeometry reference,
    required double x0,
    required double y0,
    required double x1,
    required double y1,
  }) async {
    final rectangle = await _native(
      'apiDepthlockSkyRectangle',
      () => bridge.apiDepthlockSkyRectangle(
        reference: _toBridgeReferenceGeometry(reference),
        x0: x0,
        y0: y0,
        x1: x1,
        y1: y1,
      ),
    );
    return _fromBridgeSkyRectangle(rectangle);
  }

  @override
  Future<int> checkDepthLockMeasurement(
    DepthLockMeasurement measurement,
  ) async {
    return _native(
      'apiDepthlockCheckMeasurement',
      () => bridge.apiDepthlockCheckMeasurement(
        measurement: _toBridgeDepthMeasurement(measurement),
      ),
    );
  }

  @override
  Future<DepthLockIngestOutcome> ingestDepthLockFrame({
    required String goalId,
    required String path,
  }) async {
    final outcome = await _native(
      'apiDepthlockIngestFrame',
      () => bridge.apiDepthlockIngestFrame(goalId: goalId, path: path),
    );
    return DepthLockIngestOutcome(
      outcome: outcome.outcome,
      state: outcome.state == null
          ? null
          : DepthLockState.fromWire(outcome.state!),
      reason: outcome.reason,
    );
  }

  @override
  Future<DepthLockGoal> replayDepthLockGoal(String goalId) async {
    final goal = await _native(
      'apiDepthlockReplayGoal',
      () => bridge.apiDepthlockReplayGoal(goalId: goalId),
    );
    return _fromBridgeDepthGoal(goal);
  }
}
