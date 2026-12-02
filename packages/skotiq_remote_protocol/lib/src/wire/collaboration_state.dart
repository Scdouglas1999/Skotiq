import 'wire_time.dart';

/// The shared viewing session's state as it travels on the event socket.
class CollaborationViewer {
  final String viewerId;
  final String name;
  final DateTime joinedAt;

  const CollaborationViewer({
    required this.viewerId,
    required this.name,
    required this.joinedAt,
  });

  Map<String, dynamic> toJson() => {
    'viewerId': viewerId,
    'name': name,
    'joinedAt': joinedAt.toWireTime(),
  };
}

class CollaborationChatMessage {
  final String viewerId;
  final String viewerName;
  final String message;
  final DateTime timestamp;

  const CollaborationChatMessage({
    required this.viewerId,
    required this.viewerName,
    required this.message,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    'viewerId': viewerId,
    'viewerName': viewerName,
    'message': message,
    'timestamp': timestamp.toWireTime(),
  };
}

class CollaborationAnnotation {
  final String annotationId;
  final String viewerId;
  final String kind;
  final Map<String, dynamic> payload;
  final DateTime timestamp;

  const CollaborationAnnotation({
    required this.annotationId,
    required this.viewerId,
    required this.kind,
    required this.payload,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    'annotationId': annotationId,
    'viewerId': viewerId,
    'kind': kind,
    'payload': payload,
    'timestamp': timestamp.toWireTime(),
  };
}

class LiveCollaborationState {
  final Map<String, dynamic>? preview;
  final Map<String, dynamic>? sessionHandoff;
  final List<CollaborationViewer> viewers;
  final List<CollaborationChatMessage> chat;
  final List<CollaborationAnnotation> annotations;

  const LiveCollaborationState({
    required this.preview,
    required this.sessionHandoff,
    required this.viewers,
    required this.chat,
    required this.annotations,
  });

  Map<String, dynamic> toJson() => {
    'preview': preview,
    'sessionHandoff': sessionHandoff,
    'viewers': viewers.map((viewer) => viewer.toJson()).toList(growable: false),
    'chat': chat.map((entry) => entry.toJson()).toList(growable: false),
    'annotations': annotations
        .map((entry) => entry.toJson())
        .toList(growable: false),
  };
}
