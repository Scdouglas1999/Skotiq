/// Plain request bodies of the collaboration routes (`CollaborationApi`).
library;

import 'request_body.dart';

/// `CollaborationApi.preview`: the preview viewers see; absent clears it.
class CollaborationPreviewUpdate {
  const CollaborationPreviewUpdate({this.preview});

  final Map<String, dynamic>? preview;

  Map<String, Object?> toJson() => {'preview': ?preview};

  factory CollaborationPreviewUpdate.fromBody(RequestBody body) =>
      CollaborationPreviewUpdate(preview: body.optionalObject('preview'));
}

/// `CollaborationApi.setSessionHandoff`: the hand-off note for the next
/// operator; absent clears it.
class SessionHandoffUpdate {
  const SessionHandoffUpdate({this.handoff});

  final Map<String, dynamic>? handoff;

  Map<String, Object?> toJson() => {'handoff': ?handoff};

  factory SessionHandoffUpdate.fromBody(RequestBody body) =>
      SessionHandoffUpdate(handoff: body.optionalObject('handoff'));
}

/// A string field trimmed: blank is refused.
String _requiredTrimmed(RequestBody body, String field, int maxLength) {
  final value = body.requireString(field, maxLength: maxLength).trim();
  if (value.isEmpty) {
    throw BadRequestError(
      field: field,
      expected: 'non-empty string',
      message: '$field must not be blank',
    );
  }
  return value;
}

/// A string field trimmed: blank reads as absent.
String? _optionalTrimmed(RequestBody body, String field, int maxLength) {
  final value = body.optionalString(field, maxLength: maxLength)?.trim();
  return value == null || value.isEmpty ? null : value;
}

/// `CollaborationApi.join`. [viewerId] is used only when the host runs
/// without authentication; the caller's identity wins otherwise.
class CollaborationJoinRequest {
  const CollaborationJoinRequest({this.viewerId, required this.name});

  final String? viewerId;
  final String name;

  Map<String, Object?> toJson() => {'viewerId': ?viewerId, 'name': name};

  factory CollaborationJoinRequest.fromBody(RequestBody body) {
    final viewerId = _optionalTrimmed(body, 'viewerId', 512);
    return CollaborationJoinRequest(
      viewerId: viewerId,
      name: _requiredTrimmed(body, 'name', 100),
    );
  }
}

/// `CollaborationApi.leave`. [viewerId] is used only when the host runs
/// without authentication.
class CollaborationLeaveRequest {
  const CollaborationLeaveRequest({this.viewerId});

  final String? viewerId;

  Map<String, Object?> toJson() => {'viewerId': ?viewerId};

  factory CollaborationLeaveRequest.fromBody(RequestBody body) =>
      CollaborationLeaveRequest(
        viewerId: _optionalTrimmed(body, 'viewerId', 512),
      );
}

/// `CollaborationApi.chat`. [viewerId] is used only when the host runs
/// without authentication.
class CollaborationChatRequest {
  const CollaborationChatRequest({
    this.viewerId,
    required this.viewerName,
    required this.message,
  });

  final String? viewerId;
  final String viewerName;
  final String message;

  Map<String, Object?> toJson() => {
    'viewerId': ?viewerId,
    'viewerName': viewerName,
    'message': message,
  };

  factory CollaborationChatRequest.fromBody(RequestBody body) {
    final viewerId = _optionalTrimmed(body, 'viewerId', 512);
    final viewerName = _requiredTrimmed(body, 'viewerName', 100);
    return CollaborationChatRequest(
      viewerId: viewerId,
      viewerName: viewerName,
      message: _requiredTrimmed(body, 'message', 4000),
    );
  }
}

/// `CollaborationApi.annotation`: [payload] is echoed to viewers as sent.
/// [viewerId] is used only when the host runs without authentication.
class CollaborationAnnotationRequest {
  const CollaborationAnnotationRequest({
    required this.annotationId,
    this.viewerId,
    required this.kind,
    required this.payload,
  });

  final String annotationId;
  final String? viewerId;
  final String kind;
  final Map<String, dynamic> payload;

  Map<String, Object?> toJson() => {
    'annotationId': annotationId,
    'viewerId': ?viewerId,
    'kind': kind,
    'payload': payload,
  };

  factory CollaborationAnnotationRequest.fromBody(RequestBody body) {
    final annotationId = _requiredTrimmed(body, 'annotationId', 256);
    final viewerId = _optionalTrimmed(body, 'viewerId', 512);
    final kind = _requiredTrimmed(body, 'kind', 64);
    return CollaborationAnnotationRequest(
      annotationId: annotationId,
      viewerId: viewerId,
      kind: kind,
      payload: body.requireObject('payload'),
    );
  }
}
