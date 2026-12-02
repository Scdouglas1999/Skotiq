/// Request bodies of the DepthLock routes that carry a DepthLock model:
/// the client encodes them with `toJson` and the host reads them with
/// `fromBody` (a 400 naming the first field it refuses).
library;

import 'package:skotiq_remote_protocol/wire_models.dart' show RequestBody;

import 'depthlock_models.dart';

/// `DepthLockApi.createGoal`. An absent [goalId] has the store make one.
class DepthLockGoalCreateRequest {
  const DepthLockGoalCreateRequest({required this.definition, this.goalId});

  final String? goalId;
  final DepthLockGoalDefinition definition;

  Map<String, Object?> toJson() => {
    'goalId': ?goalId,
    'definition': definition.toJson(),
  };

  factory DepthLockGoalCreateRequest.fromBody(RequestBody body) {
    final goalId = body.optionalString('goalId', maxLength: 200);
    return DepthLockGoalCreateRequest(
      goalId: goalId,
      definition: body.requireDecoded(
        'definition',
        DepthLockGoalDefinition.fromJson,
      ),
    );
  }
}

/// `DepthLockApi.reviseGoal`: the revision the caller believes it replaces.
class DepthLockGoalRevisionRequest {
  const DepthLockGoalRevisionRequest({
    required this.expectedRevision,
    required this.definition,
  });

  final int expectedRevision;
  final DepthLockGoalDefinition definition;

  Map<String, Object?> toJson() => {
    'expectedRevision': expectedRevision,
    'definition': definition.toJson(),
  };

  factory DepthLockGoalRevisionRequest.fromBody(RequestBody body) {
    final expectedRevision = body.requireInt('expectedRevision', min: 0);
    return DepthLockGoalRevisionRequest(
      expectedRevision: expectedRevision,
      definition: body.requireDecoded(
        'definition',
        DepthLockGoalDefinition.fromJson,
      ),
    );
  }
}

/// `DepthLockApi.skyRectangle`: a pixel rectangle of [reference].
class DepthLockSkyRectangleRequest {
  const DepthLockSkyRectangleRequest({
    required this.reference,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final ReferenceGeometry reference;
  final double x0;
  final double y0;
  final double x1;
  final double y1;

  Map<String, Object?> toJson() => {
    'reference': reference.toJson(),
    'x0': x0,
    'y0': y0,
    'x1': x1,
    'y1': y1,
  };

  factory DepthLockSkyRectangleRequest.fromBody(RequestBody body) {
    final reference = body.requireDecoded(
      'reference',
      ReferenceGeometry.fromJson,
    );
    final x0 = body.requireDouble('x0');
    final y0 = body.requireDouble('y0');
    final x1 = body.requireDouble('x1');
    return DepthLockSkyRectangleRequest(
      reference: reference,
      x0: x0,
      y0: y0,
      x1: x1,
      y1: body.requireDouble('y1'),
    );
  }
}

/// `DepthLockApi.checkMeasurement`.
class DepthLockMeasurementCheckRequest {
  const DepthLockMeasurementCheckRequest(this.measurement);

  final DepthLockMeasurement measurement;

  Map<String, Object?> toJson() => {'measurement': measurement.toJson()};

  factory DepthLockMeasurementCheckRequest.fromBody(RequestBody body) =>
      DepthLockMeasurementCheckRequest(
        body.requireDecoded('measurement', DepthLockMeasurement.fromJson),
      );
}
