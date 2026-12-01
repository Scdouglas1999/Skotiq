import '../collaboration/live_collaboration_session.dart';
import '../wire/wire_time.dart';

/// The `type` word of each text frame on the event socket
/// ([WebSocketApi.events]). Host and client match frames by these words only.
enum EventSocketFrameType {
  /// A host event: the event's own JSON beside `type` (and `replay: true` when
  /// it is replayed from the host's buffer on reconnect).
  event('event'),
  resyncRequired('resync_required'),
  collaborationState('collaboration_state'),
  ping('ping'),
  pong('pong'),
  error('error'),

  /// A notification the host's push service publishes; the frame is that
  /// service's own envelope.
  pushNotification('push_notification'),
  collaborationJoin('collaboration.join'),
  collaborationLeave('collaboration.leave');

  const EventSocketFrameType(this.word);

  final String word;

  /// The type [frame] names; null for a word this build does not know.
  static EventSocketFrameType? of(Map<String, dynamic> frame) {
    final word = frame['type'];
    for (final type in values) {
      if (type.word == word) return type;
    }
    return null;
  }
}

/// An event frame around [event], the event's own JSON.
Map<String, dynamic> eventSocketEventFrame(
  Map<String, dynamic> event, {
  bool replay = false,
}) => {
  'type': EventSocketFrameType.event.word,
  if (replay) 'replay': true,
  ...event,
};

/// Whether an event frame was replayed from the host's buffer.
bool isReplayedEventFrame(Map<String, dynamic> frame) =>
    frame['replay'] == true;

/// A heartbeat in either direction: each side pings the other, and answers a
/// ping with a pong.
final class EventSocketHeartbeat {
  const EventSocketHeartbeat.ping(this.at) : type = EventSocketFrameType.ping;
  const EventSocketHeartbeat.pong(this.at) : type = EventSocketFrameType.pong;

  final EventSocketFrameType type;
  final DateTime at;

  Map<String, dynamic> toJson() => {
    'type': type.word,
    'timestamp': at.toWireTime(),
  };
}

/// Why the host could not replay the events a reconnecting client missed.
enum ResyncReason {
  /// The host restarted since the client's cursor was taken.
  instanceChanged('instance_changed'),

  /// The host's replay buffer no longer holds the client's cursor.
  missedTooMany('missed_too_many');

  const ResyncReason(this.word);

  final String word;
}

/// The host's answer to a reconnect whose cursor it cannot replay from. The
/// socket stays open; the client drops its cursor and refetches its state.
final class ResyncRequiredFrame {
  const ResyncRequiredFrame({
    required this.reason,
    required this.currentSeq,
    required this.currentInstance,
    this.oldestRetainedSeq,
  });

  ResyncRequiredFrame.of(
    ResyncReason reason, {
    required int currentSeq,
    required String currentInstance,
    int? oldestRetainedSeq,
  }) : this(
         reason: reason.word,
         currentSeq: currentSeq,
         currentInstance: currentInstance,
         oldestRetainedSeq: oldestRetainedSeq,
       );

  factory ResyncRequiredFrame.fromJson(Map<String, dynamic> json) {
    final reason = json['reason'];
    final currentSeq = json['currentSeq'];
    final currentInstance = json['currentInstance'];
    final oldest = json['oldestRetainedSeq'];
    return ResyncRequiredFrame(
      reason: reason is String ? reason : 'unknown',
      currentSeq: currentSeq is int ? currentSeq : null,
      currentInstance: currentInstance is String ? currentInstance : null,
      oldestRetainedSeq: oldest is int ? oldest : null,
    );
  }

  /// A [ResyncReason] word.
  final String reason;
  final int? currentSeq;
  final String? currentInstance;
  final int? oldestRetainedSeq;

  Map<String, dynamic> toJson() => {
    'type': EventSocketFrameType.resyncRequired.word,
    'reason': reason,
    'currentSeq': currentSeq,
    'currentInstance': currentInstance,
    if (oldestRetainedSeq != null) 'oldestRetainedSeq': oldestRetainedSeq,
  };
}

/// The host's collaboration state, sent when a socket opens and on every
/// change.
final class CollaborationStateFrame {
  const CollaborationStateFrame(this.state);

  final LiveCollaborationState state;

  Map<String, dynamic> toJson() => {
    'type': EventSocketFrameType.collaborationState.word,
    'state': state.toJson(),
  };
}

/// The host's answer to a client frame it refuses. The socket stays open.
final class EventSocketErrorFrame {
  const EventSocketErrorFrame(this.message);

  final String message;

  Map<String, dynamic> toJson() => {
    'type': EventSocketFrameType.error.word,
    'message': message,
  };
}

/// A client joining the host's viewer list under [name]. A host with
/// authentication uses the socket's token identity, not [viewerId].
final class CollaborationJoinFrame {
  const CollaborationJoinFrame({
    required this.name,
    this.viewerId,
    this.deviceName,
  });

  /// A name or viewer id of the wrong type throws.
  factory CollaborationJoinFrame.fromJson(Map<String, dynamic> json) =>
      CollaborationJoinFrame(
        name: json['name'] as String?,
        viewerId: json['viewerId'] as String?,
        deviceName: json['deviceName'] is String
            ? json['deviceName'] as String
            : null,
      );

  /// Null or empty in a frame the host refuses.
  final String? name;
  final String? viewerId;
  final String? deviceName;

  Map<String, dynamic> toJson() => {
    'type': EventSocketFrameType.collaborationJoin.word,
    if (viewerId != null && viewerId!.isNotEmpty) 'viewerId': viewerId,
    if (deviceName != null && deviceName!.isNotEmpty) 'deviceName': deviceName,
    'name': name,
  };
}

/// A client leaving the host's viewer list.
final class CollaborationLeaveFrame {
  const CollaborationLeaveFrame({this.viewerId});

  factory CollaborationLeaveFrame.fromJson(Map<String, dynamic> json) =>
      CollaborationLeaveFrame(viewerId: json['viewerId'] as String?);

  final String? viewerId;

  Map<String, dynamic> toJson() => {
    'type': EventSocketFrameType.collaborationLeave.word,
    'viewerId': viewerId,
  };
}
