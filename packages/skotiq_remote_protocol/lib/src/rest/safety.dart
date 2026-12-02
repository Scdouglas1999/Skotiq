/// Plain request bodies of the safety-monitor routes.
library;

import 'request_body.dart';

/// `SafetyMonitorApi.acknowledgeUnsafe`: an unsafe reading acknowledged for
/// [durationMinutes] (the host holds it 60 minutes when absent).
class SafetyAcknowledgeRequest {
  const SafetyAcknowledgeRequest({
    required this.reason,
    this.durationMinutes,
    this.deviceId,
  });

  final String reason;
  final int? durationMinutes;
  final String? deviceId;

  Map<String, Object?> toJson() => {
    'reason': reason,
    'durationMinutes': ?durationMinutes,
    'deviceId': ?deviceId,
  };

  factory SafetyAcknowledgeRequest.fromBody(RequestBody body) =>
      SafetyAcknowledgeRequest(
        reason: body.requireString('reason'),
        durationMinutes: body.optionalInt('durationMinutes', min: 1),
        deviceId: body.optionalString('deviceId'),
      );
}
