part of '../network_backend.dart';

/// Remote (REST) client for the host's DepthLock goal store
/// (`/api/depthlock/*`).
///
/// The core models ARE the wire shape, so there is no second DTO layer here:
/// every response is decoded straight through `fromJson` and every request
/// body built from `toJson`. What this mixin adds is the refusal to guess —
/// a response missing its envelope key throws rather than handing back an
/// empty goal list, because "the host has no goals" and "the host answered
/// something else" are different facts and only one of them is safe to show.
///
/// Stale revisions come back as a 409 and validation refusals as a 400, both
/// carrying the native reason, which the caller shows as it is.
mixin _NetworkBackendDepthLockOperations on NetworkBackendTransport {
  /// The value at [key], or a [ValidationException] naming what was missing.
  Map<String, dynamic> _depthLockObject(
    Map<String, dynamic> response,
    String key,
  ) {
    final value = response[key];
    if (value is! Map) {
      throw ValidationException(
        message: 'DepthLock response carries no "$key" object',
        userMessage: 'The host returned an unexpected DepthLock response.',
      );
    }
    return value.cast<String, dynamic>();
  }

  @override
  Future<DepthLockStatus> depthLockStatus() async {
    final response = await _get(DepthLockApi.getStatus);
    return DepthLockStatus.fromJson(_depthLockObject(response, 'status'));
  }

  @override
  Future<List<DepthLockGoal>> listDepthLockGoals() async {
    final response = await _get(DepthLockApi.listGoals);
    return _rowsFromJson(response['goals'], DepthLockGoal.fromJson);
  }

  @override
  Future<DepthLockGoal> getDepthLockGoal(String goalId) async {
    final response = await _get(DepthLockApi.getGoal, path: {'goalId': goalId});
    return DepthLockGoal.fromJson(_depthLockObject(response, 'goal'));
  }

  @override
  Future<DepthLockGoal> createDepthLockGoal(
    DepthLockGoalDefinition definition, {
    String? goalId,
  }) async {
    final response = await _post(
      DepthLockApi.createGoal,
      body: DepthLockGoalCreateRequest(
        goalId: goalId,
        definition: definition,
      ).toJson(),
    );
    return DepthLockGoal.fromJson(_depthLockObject(response, 'goal'));
  }

  @override
  Future<DepthLockGoal> reviseDepthLockGoal({
    required String goalId,
    required int expectedRevision,
    required DepthLockGoalDefinition definition,
  }) async {
    final response = await _put(
      DepthLockApi.reviseGoal,
      path: {'goalId': goalId},
      body: DepthLockGoalRevisionRequest(
        expectedRevision: expectedRevision,
        definition: definition,
      ).toJson(),
    );
    return DepthLockGoal.fromJson(_depthLockObject(response, 'goal'));
  }

  @override
  Future<DepthLockGoal> setDepthLockGoalPreferences({
    required String goalId,
    required int expectedRevision,
    required bool enabled,
    required bool automaticCompletion,
  }) async {
    final response = await _post(
      DepthLockApi.setPreferences,
      path: {'goalId': goalId},
      body: DepthLockPreferencesRequest(
        expectedRevision: expectedRevision,
        enabled: enabled,
        automaticCompletion: automaticCompletion,
      ).toJson(),
    );
    return DepthLockGoal.fromJson(_depthLockObject(response, 'goal'));
  }

  @override
  Future<void> removeDepthLockGoal({
    required String goalId,
    required int expectedRevision,
  }) async {
    // The revision rides in the query string because the transport's DELETE
    // carries no body, matching every other conditional delete on this client.
    await _delete(
      DepthLockApi.removeGoal,
      path: {'goalId': goalId},
      query: {'expectedRevision': expectedRevision},
    );
  }

  /// Has the host anchor a region marked on one of its frames. The host may
  /// plate-solve the frame first, so this waits longer than a plain read.
  Future<DepthLockAnchoredGoal> anchorDepthLockRegion(
    DepthLockAnchorRequest request,
  ) async {
    final response = await _post(
      DepthLockApi.anchorRegion,
      body: request.toJson(),
      timeout: const Duration(minutes: 5),
    );
    return DepthLockAnchoredGoal.fromJson(
      _depthLockObject(response, 'anchored'),
    );
  }

  @override
  Future<DepthLockReferenceInfo> inspectDepthLockReference(String path) async {
    final response = await _post(
      DepthLockApi.inspectReference,
      body: DepthLockPathRequest(path: path).toJson(),
    );
    return DepthLockReferenceInfo.fromJson(
      _depthLockObject(response, 'reference'),
    );
  }

  @override
  Future<SkyRectangle> depthLockSkyRectangle({
    required ReferenceGeometry reference,
    required double x0,
    required double y0,
    required double x1,
    required double y1,
  }) async {
    final response = await _post(
      DepthLockApi.skyRectangle,
      body: DepthLockSkyRectangleRequest(
        reference: reference,
        x0: x0,
        y0: y0,
        x1: x1,
        y1: y1,
      ).toJson(),
    );
    return SkyRectangle.fromJson(_depthLockObject(response, 'rectangle'));
  }

  @override
  Future<DepthLockFloorSuggestion> suggestDepthLockFloor({
    required String referencePath,
    required String darkPath,
    required String flatPath,
    required double scaleArcsec,
    double? pixelScaleArcsec,
  }) async {
    final response = await _post(
      DepthLockApi.suggestFloor,
      body: DepthLockFloorRequest(
        referencePath: referencePath,
        darkPath: darkPath,
        flatPath: flatPath,
        scaleArcsec: scaleArcsec,
        pixelScaleArcsec: pixelScaleArcsec,
      ).toJson(),
    );
    return DepthLockFloorSuggestion.fromJson(
      _depthLockObject(response, 'suggestion'),
    );
  }

  @override
  Future<int> checkDepthLockMeasurement(
    DepthLockMeasurement measurement,
  ) async {
    final response = await _post(
      DepthLockApi.checkMeasurement,
      body: DepthLockMeasurementCheckRequest(measurement).toJson(),
    );
    final cells = response['cells'];
    if (cells is! int) {
      throw const ValidationException(
        message: 'DepthLock measurement check returned no "cells" count',
        userMessage: 'The host returned an unexpected DepthLock response.',
      );
    }
    return cells;
  }

  @override
  Future<DepthLockIngestOutcome> ingestDepthLockFrame({
    required String goalId,
    required String path,
  }) async {
    final response = await _post(
      DepthLockApi.ingestFrame,
      path: {'goalId': goalId},
      body: DepthLockPathRequest(path: path).toJson(),
    );
    return DepthLockIngestOutcome.fromJson(
      _depthLockObject(response, 'outcome'),
    );
  }

  @override
  Future<List<DepthLockCurvePoint>> depthLockGoalCurve(
    String goalId, {
    int maxPoints = 60,
  }) async {
    final response = await _get(
      DepthLockApi.goalCurve,
      path: {'goalId': goalId},
      query: {'maxPoints': maxPoints},
    );
    return _rowsFromJson(response['points'], DepthLockCurvePoint.fromJson);
  }

  @override
  Future<DepthLockGoal> replayDepthLockGoal(String goalId) async {
    final response = await _post(
      DepthLockApi.replayGoal,
      path: {'goalId': goalId},
    );
    return DepthLockGoal.fromJson(_depthLockObject(response, 'goal'));
  }
}
