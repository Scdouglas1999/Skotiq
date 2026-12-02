/// Plain request bodies of the target routes (`TargetApi`).
library;

import 'request_body.dart';

/// `POST /api/targets`: a new target. Absent counts read as zero, [minAltitude]
/// as 30 degrees.
class TargetCreateRequest {
  const TargetCreateRequest({
    required this.name,
    this.catalogId,
    required this.ra,
    required this.dec,
    this.objectType,
    this.constellation,
    this.magnitude,
    this.sizeArcmin,
    this.positionAngle,
    this.minAltitude = 30.0,
    this.notes,
    this.isFavorite = false,
    this.priority = 0,
    this.totalPlannedSubs = 0,
    this.capturedSubs = 0,
    this.totalIntegrationSecs = 0.0,
    this.goalIntegrationSecs = 0.0,
    this.filterProgress,
  });

  final String name;
  final String? catalogId;
  final double ra;
  final double dec;
  final String? objectType;
  final String? constellation;
  final double? magnitude;
  final double? sizeArcmin;
  final double? positionAngle;
  final double minAltitude;
  final String? notes;
  final bool isFavorite;
  final int priority;
  final int totalPlannedSubs;
  final int capturedSubs;
  final double totalIntegrationSecs;
  final double goalIntegrationSecs;
  final String? filterProgress;

  Map<String, Object?> toJson() => {
    'name': name,
    'catalogId': ?catalogId,
    'ra': ra,
    'dec': dec,
    'objectType': ?objectType,
    'constellation': ?constellation,
    'magnitude': ?magnitude,
    'sizeArcmin': ?sizeArcmin,
    'positionAngle': ?positionAngle,
    'minAltitude': minAltitude,
    'notes': ?notes,
    'isFavorite': isFavorite,
    'priority': priority,
    'totalPlannedSubs': totalPlannedSubs,
    'capturedSubs': capturedSubs,
    'totalIntegrationSecs': totalIntegrationSecs,
    'goalIntegrationSecs': goalIntegrationSecs,
    'filterProgress': ?filterProgress,
  };

  factory TargetCreateRequest.fromBody(RequestBody body) => TargetCreateRequest(
    name: body.requireString('name'),
    catalogId: body.optionalString('catalogId'),
    ra: body.requireDouble('ra', min: 0, max: 24),
    dec: body.requireDouble('dec', min: -90, max: 90),
    objectType: body.optionalString('objectType'),
    constellation: body.optionalString('constellation'),
    magnitude: body.optionalDouble('magnitude'),
    sizeArcmin: body.optionalDouble('sizeArcmin', min: 0),
    positionAngle: body.optionalDouble('positionAngle', min: 0, max: 360),
    minAltitude: body.optionalDouble('minAltitude', min: 0, max: 90) ?? 30.0,
    notes: body.optionalString('notes'),
    isFavorite: body.optionalBool('isFavorite') ?? false,
    priority: body.optionalInt('priority', min: 0) ?? 0,
    totalPlannedSubs: body.optionalInt('totalPlannedSubs', min: 0) ?? 0,
    capturedSubs: body.optionalInt('capturedSubs', min: 0) ?? 0,
    totalIntegrationSecs:
        body.optionalDouble('totalIntegrationSecs', min: 0) ?? 0.0,
    goalIntegrationSecs:
        body.optionalDouble('goalIntegrationSecs', min: 0) ?? 0.0,
    filterProgress: body.optionalString('filterProgress'),
  );
}

/// `PlanningDataApi.setTargetConstraintEnabled`: turn constraint [id] on or
/// off.
class TargetConstraintEnabledUpdate {
  const TargetConstraintEnabledUpdate({
    required this.id,
    required this.enabled,
  });

  final int id;
  final bool enabled;

  Map<String, Object?> toJson() => {'id': id, 'enabled': enabled};

  factory TargetConstraintEnabledUpdate.fromBody(RequestBody body) =>
      TargetConstraintEnabledUpdate(
        id: body.requireInt('id'),
        enabled: body.requireBool('enabled'),
      );
}
