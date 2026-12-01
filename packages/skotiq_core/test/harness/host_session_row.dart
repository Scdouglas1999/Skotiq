import 'package:skotiq_core/database.dart';

/// A `/api/sessions` row as a host sends it: [imagingSessionToWire] of a
/// session with no frames counted yet.
Map<String, dynamic> hostSessionRow({
  required int id,
  required DateTime startTime,
  String? name,
  DateTime? endTime,
  String status = 'completed',
}) => imagingSessionToWire(
  ImagingSession(
    id: id,
    name: name,
    startTime: startTime,
    endTime: endTime,
    totalExposures: 0,
    successfulExposures: 0,
    failedExposures: 0,
    totalIntegrationSecs: 0,
    autofocusCount: 0,
    status: status,
  ),
);
