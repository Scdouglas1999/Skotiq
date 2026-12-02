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
