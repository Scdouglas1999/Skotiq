/// Request bodies of the scheduler routes (`SchedulerApi`, and the removed
/// targets of `PlanningDataApi`).
library;

import 'request_body.dart';

/// `SchedulerApi.control`. [confirmWarnings] (only a JSON `true`) starts a
/// scheduler whose readiness has warnings.
class SchedulerControlRequest {
  const SchedulerControlRequest({
    required this.action,
    this.confirmWarnings = false,
  });

  static const actions = {'start', 'pause', 'resume', 'stop', 'evaluate'};

  final String action;
  final bool confirmWarnings;

  Map<String, Object?> toJson() => {
    'action': action,
    'confirmWarnings': confirmWarnings,
  };

  factory SchedulerControlRequest.fromBody(RequestBody body) {
    final action = body.requireString('action');
    final confirmWarnings = body.json['confirmWarnings'] == true;
    if (!actions.contains(action)) {
      throw BadRequestError(
        field: 'action',
        expected: 'one_of:start,pause,resume,stop,evaluate',
        message: 'Unknown scheduler action',
      );
    }
    return SchedulerControlRequest(
      action: action,
      confirmWarnings: confirmWarnings,
    );
  }
}

/// The scoring weights of [SchedulerConfigUpdate], each 0..3.
class SchedulerWeightsFields {
  const SchedulerWeightsFields({
    required this.altitude,
    required this.meridian,
    required this.moon,
    required this.timeRemaining,
    required this.filterCoverage,
    required this.userPriority,
  });

  final double altitude;
  final double meridian;
  final double moon;
  final double timeRemaining;
  final double filterCoverage;
  final double userPriority;

  Map<String, Object?> toJson() => {
    'altitude': altitude,
    'meridian': meridian,
    'moon': moon,
    'timeRemaining': timeRemaining,
    'filterCoverage': filterCoverage,
    'userPriority': userPriority,
  };

  /// A refused weight is named by its own key (`moon`), not its path.
  factory SchedulerWeightsFields.fromBody(RequestBody body) {
    double weight(String field) => body.requireDouble(field, min: 0, max: 3);
    final altitude = weight('altitude');
    final meridian = weight('meridian');
    final moon = weight('moon');
    final timeRemaining = weight('timeRemaining');
    final filterCoverage = weight('filterCoverage');
    return SchedulerWeightsFields(
      altitude: altitude,
      meridian: meridian,
      moon: moon,
      timeRemaining: timeRemaining,
      filterCoverage: filterCoverage,
      userPriority: weight('userPriority'),
    );
  }
}

/// `SchedulerApi.updateConfig`: hysteresis 1..2, minimum altitude 0..60
/// degrees, and the weights.
class SchedulerConfigUpdate {
  const SchedulerConfigUpdate({
    required this.hysteresisRatio,
    required this.minAltitudeDegrees,
    required this.weights,
  });

  final double hysteresisRatio;
  final double minAltitudeDegrees;
  final SchedulerWeightsFields weights;

  Map<String, Object?> toJson() => {
    'hysteresisRatio': hysteresisRatio,
    'minAltitudeDegrees': minAltitudeDegrees,
    'weights': weights.toJson(),
  };

  /// The weights must be an object before anything else is read.
  factory SchedulerConfigUpdate.fromBody(RequestBody body) {
    final weights = body.json['weights'];
    if (weights is! Map) {
      throw BadRequestError(
        field: 'weights',
        expected: 'object',
        message: 'Scheduler weights must be an object',
      );
    }
    final hysteresisRatio = body.requireDouble(
      'hysteresisRatio',
      min: 1,
      max: 2,
    );
    final minAltitudeDegrees = body.requireDouble(
      'minAltitudeDegrees',
      min: 0,
      max: 60,
    );
    return SchedulerConfigUpdate(
      hysteresisRatio: hysteresisRatio,
      minAltitudeDegrees: minAltitudeDegrees,
      weights: SchedulerWeightsFields.fromBody(
        RequestBody(weights.cast<String, dynamic>()),
      ),
    );
  }
}

/// `SchedulerApi.optimizeTargets`. [targetIds] may be sent as numeric
/// strings. An empty list reads nothing further: the host answers it with
/// its own 400. [strategy] is `transitTime` when absent.
class OptimizeTargetsRequest {
  const OptimizeTargetsRequest({
    required this.targetIds,
    this.strategy = 'transitTime',
    this.minAltitude,
  });

  final List<int> targetIds;
  final String strategy;
  final double? minAltitude;

  Map<String, Object?> toJson() => {
    'targetIds': targetIds,
    'strategy': strategy,
    'minAltitude': ?minAltitude,
  };

  factory OptimizeTargetsRequest.fromBody(RequestBody body) {
    final rawIds = body.json['targetIds'];
    if (rawIds is! List) {
      throw BadRequestError(field: 'targetIds', expected: 'array<integer>');
    }
    final targetIds = <int>[];
    for (final v in rawIds) {
      if (v is int) {
        targetIds.add(v);
      } else if (v is String) {
        final parsed = int.tryParse(v);
        if (parsed == null) {
          throw BadRequestError(
            field: 'targetIds',
            expected: 'array<integer>',
            message: 'Element "$v" is not a valid integer',
          );
        }
        targetIds.add(parsed);
      } else {
        throw BadRequestError(field: 'targetIds', expected: 'array<integer>');
      }
    }
    if (targetIds.isEmpty) return const OptimizeTargetsRequest(targetIds: []);
    final strategy = body.optionalString('strategy') ?? 'transitTime';
    return OptimizeTargetsRequest(
      targetIds: targetIds,
      strategy: strategy,
      minAltitude: body.optionalDouble('minAltitude'),
    );
  }
}

/// `PlanningDataApi.removeSchedulerTarget`: one target ([targetId]) leaves
/// the queue, or with [all] every target does.
class SchedulerTargetRemoval {
  const SchedulerTargetRemoval.one(int this.targetId) : all = false;
  const SchedulerTargetRemoval.all() : all = true, targetId = null;

  final bool all;
  final int? targetId;

  Map<String, Object?> toJson() => all ? {'all': true} : {'targetId': targetId};

  factory SchedulerTargetRemoval.fromBody(RequestBody body) {
    final removeAll = body.optionalBool('all') ?? false;
    return removeAll
        ? const SchedulerTargetRemoval.all()
        : SchedulerTargetRemoval.one(body.requireInt('targetId', min: 1));
  }
}
