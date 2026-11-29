import '../../../database/database.dart' as db;
import 'package:skotiq_remote_protocol/codec.dart';

/// Decode a `/api/sessions` wire row into the Drift [db.ImagingSession] shape.
db.ImagingSession imagingSessionFromWireJson(Map<String, dynamic> json) {
  return db.ImagingSession(
    id: json['id'] as int,
    name: json['name'] as String?,
    profileId: json['profileId'] as int?,
    targetId: json['targetId'] as int?,
    startTime: requiredDate(json, 'startTime', 'session'),
    endTime: optionalDate(json, 'endTime', 'session'),
    totalExposures: json['totalExposures'] as int? ?? 0,
    successfulExposures: json['successfulExposures'] as int? ?? 0,
    failedExposures: json['failedExposures'] as int? ?? 0,
    totalIntegrationSecs:
        (json['totalIntegrationSecs'] as num?)?.toDouble() ?? 0.0,
    avgTemperature: (json['avgTemperature'] as num?)?.toDouble(),
    avgHumidity: (json['avgHumidity'] as num?)?.toDouble(),
    avgSeeing: (json['avgSeeing'] as num?)?.toDouble(),
    avgHfr: (json['avgHfr'] as num?)?.toDouble(),
    avgGuidingRms: (json['avgGuidingRms'] as num?)?.toDouble(),
    autofocusCount: json['autofocusCount'] as int? ?? 0,
    notes: json['notes'] as String?,
    status: json['status'] as String? ?? 'completed',
    sequenceId: json['sequenceId'] as int?,
    equipmentSnapshot: json['equipmentSnapshot'] as String?,
  );
}
