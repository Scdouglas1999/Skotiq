/// Plain request bodies of the imaging-session ownership routes.
library;

import 'request_body.dart';

/// `POST` claim of the imaging session by a client.
class SessionClaimRequest {
  const SessionClaimRequest({this.clientName, this.clientId});

  final String? clientName;
  final String? clientId;

  Map<String, Object?> toJson() => {
    'clientName': ?clientName,
    'clientId': ?clientId,
  };

  factory SessionClaimRequest.fromBody(RequestBody body) => SessionClaimRequest(
    clientName: body.optionalString('clientName', maxLength: 120),
    clientId: body.optionalString('clientId', maxLength: 120),
  );
}

/// `POST` take-over of the imaging session from its owner, with the [reason] shown to them.
class SessionTakeOverRequest {
  const SessionTakeOverRequest({
    required this.reason,
    this.clientName,
    this.clientId,
  });

  final String reason;
  final String? clientName;
  final String? clientId;

  Map<String, Object?> toJson() => {
    'reason': reason,
    'clientName': ?clientName,
    'clientId': ?clientId,
  };

  factory SessionTakeOverRequest.fromBody(RequestBody body) =>
      SessionTakeOverRequest(
        reason: body.requireString('reason', maxLength: 240),
        clientName: body.optionalString('clientName', maxLength: 120),
        clientId: body.optionalString('clientId', maxLength: 120),
      );
}
