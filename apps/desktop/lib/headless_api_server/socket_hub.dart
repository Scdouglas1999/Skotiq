/// The host's event sockets: who is connected under which identity, the
/// heartbeat that closes stale ones, the collaboration frames clients send,
/// and the connected-client count the GUI shows.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../headless_api/request_context.dart' as ctx;

/// The open event sockets of one host server.
class EventSocketHub {
  EventSocketHub({
    required this.container,
    required this.collaborationManager,
    required this.heartbeatInterval,
    required this.heartbeatTimeout,
  });

  final ProviderContainer container;
  final LiveCollaborationSessionManager collaborationManager;
  final Duration heartbeatInterval;
  final Duration heartbeatTimeout;

  final List<WebSocketChannel> _sockets = [];
  final Map<WebSocketChannel, String> _socketViewerIds = {};

  /// SHA-256 digest of the bearer token that authenticated each connected
  /// socket, taken at upgrade from the request context the auth middleware
  /// set. It is the socket's `viewerId` for `collaboration.join`; a
  /// client-supplied value is ignored. Null for sockets on a server that asks
  /// for no token; those take the client's viewerId.
  final Map<WebSocketChannel, String?> _socketAuthIdentities = {};

  final Map<WebSocketChannel, DateTime> _socketLastSeenAt = {};

  /// The listener of each socket, canceled when the server stops so no
  /// socket callback runs after the server and its container are gone.
  final Map<WebSocketChannel, StreamSubscription<dynamic>>
  _socketSubscriptions = {};

  /// Broadcasts the socket count on every attach/drop. Broadcast because both
  /// the GUI status bar and tests observe it, and it outlives individual
  /// start/stop cycles of the same server object.
  final StreamController<int> _connectedClientCountController =
      StreamController<int>.broadcast();
  Timer? _heartbeatTimer;

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message, {Map<String, Object?>? fields}) =>
      _logger.info(message, source: 'HeadlessApiServer', fields: fields);
  void _logWarning(String message, {Map<String, Object?>? fields}) =>
      _logger.warning(message, source: 'HeadlessApiServer', fields: fields);

  bool get isEmpty => _sockets.isEmpty;

  /// Number of remote clients holding an event socket open. The collaboration
  /// manager's viewer list counts only co-imaging participants, so a paired
  /// phone that streams `/events` all night is counted here.
  int get connectedClientCount => _sockets.length;

  Stream<int> get connectedClientCountStream =>
      _connectedClientCountController.stream;

  void _publishConnectedClientCount() {
    if (_connectedClientCountController.isClosed) return;
    _connectedClientCountController.add(_sockets.length);
  }

  /// Sends [encoded] to every open socket; a failed send is logged with
  /// [failure] and the rest still get it.
  void sendToAll(String encoded, String failure) {
    for (final socket in List.of(_sockets)) {
      try {
        socket.sink.add(encoded);
      } catch (e) {
        _logWarning('$failure: $e');
      }
    }
  }

  /// Opens an event socket for the client that authenticated as
  /// [authIdentity]. [catchUp] runs first and may send the socket the events
  /// it missed, so replayed and live events never interleave.
  void open(
    WebSocketChannel socket,
    String? authIdentity, {
    required void Function() catchUp,
  }) {
    _socketAuthIdentities[socket] = authIdentity;
    catchUp();
    _attach(socket);
  }

  void _attach(WebSocketChannel socket) {
    _sockets.add(socket);
    _socketLastSeenAt[socket] = DateTime.now();
    _publishConnectedClientCount();
    _ensureHeartbeatTimer();
    _logInfo('New WebSocket connection');
    try {
      socket.sink.add(
        jsonEncode(
          CollaborationStateFrame(collaborationManager.state).toJson(),
        ),
      );
    } catch (e) {
      _logWarning('Initial WebSocket send failed: $e');
      _remove(socket);
      unawaited(socket.sink.close());
      return;
    }

    _socketSubscriptions[socket] = socket.stream.listen(
      (message) {
        try {
          _socketLastSeenAt[socket] = DateTime.now();
          final data = jsonDecode(message) as Map<String, dynamic>;
          switch (EventSocketFrameType.of(data)) {
            case EventSocketFrameType.ping:
              socket.sink.add(
                jsonEncode(EventSocketHeartbeat.pong(DateTime.now()).toJson()),
              );
            case EventSocketFrameType.pong:
              return;
            default:
              _handleCollaborationMessage(socket, data);
          }
        } on Object catch (e) {
          // A malformed frame is logged and skipped; the socket stays open.
          _logWarning('WebSocket inbound frame parse failed: $e');
        }
      },
      onDone: () {
        _remove(socket);
        _logInfo('WebSocket disconnected');
      },
      onError: (error) {
        _remove(socket);
        _logWarning('WebSocket error: $error');
      },
    );
  }

  void _remove(WebSocketChannel socket) {
    final viewerId = _socketViewerIds.remove(socket);
    if (viewerId != null) {
      collaborationManager.removeViewer(viewerId);
    }
    final linked = _socketAuthIdentities.containsKey(socket);
    final authIdentity = _socketAuthIdentities.remove(socket);
    _socketLastSeenAt.remove(socket);
    final subscription = _socketSubscriptions.remove(socket);
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    _sockets.remove(socket);
    _publishConnectedClientCount();
    if (_sockets.isEmpty) {
      _heartbeatTimer?.cancel();
      _heartbeatTimer = null;
    }
    if (linked && !_socketAuthIdentities.containsValue(authIdentity)) {
      unawaited(_endLinkedActionHold(authIdentity));
    }
  }

  /// The client that authenticated as [authIdentity] has no link left, so a
  /// manual action it was running can no longer release the run it holds.
  /// The hold ends and the run stays paused; it is never resumed here.
  Future<void> _endLinkedActionHold(String? authIdentity) async {
    try {
      final released = await container
          .read(sequencerBackendProvider)
          .sequencerReleaseActionHold(
            holder: ctx.actionHolderFor(authIdentity),
          );
      if (released) {
        _logInfo(
          'A linked client left while its manual action held the run; '
          'the run stays paused.',
        );
      }
    } catch (e) {
      _logWarning("Could not end a departed client's action hold: $e");
    }
  }

  void _ensureHeartbeatTimer() {
    if (heartbeatInterval <= Duration.zero || _heartbeatTimer != null) {
      return;
    }

    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      final now = DateTime.now();
      for (final socket in List.of(_sockets)) {
        final lastSeenAt = _socketLastSeenAt[socket];
        if (lastSeenAt != null &&
            now.difference(lastSeenAt) > heartbeatTimeout) {
          _logWarning('Closing stale WebSocket after heartbeat timeout');
          _remove(socket);
          unawaited(socket.sink.close());
          continue;
        }

        try {
          socket.sink.add(jsonEncode(EventSocketHeartbeat.ping(now).toJson()));
        } catch (e) {
          _logWarning('WebSocket heartbeat failed: $e');
          _remove(socket);
          unawaited(socket.sink.close());
        }
      }
    });
  }

  /// Stops the heartbeat; [closeAll] closes the sockets.
  void stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  void _handleCollaborationMessage(
    WebSocketChannel socket,
    Map<String, dynamic> data,
  ) {
    // The socket's viewer is the digest of the token that opened it; only a
    // server run without authentication takes the client's viewerId.
    final authIdentity = _socketAuthIdentities[socket];
    switch (EventSocketFrameType.of(data)) {
      case EventSocketFrameType.collaborationJoin:
        final join = CollaborationJoinFrame.fromJson(data);
        final clientViewerId = join.viewerId;
        final name = join.name;
        if (name == null || name.isEmpty) {
          _sendError(socket, 'collaboration.join requires a name');
          return;
        }
        // A different client viewerId is logged as an impersonation attempt
        // and replaced, not refused.
        final effectiveViewerId = authIdentity ?? clientViewerId;
        if (effectiveViewerId == null || effectiveViewerId.isEmpty) {
          _sendError(
            socket,
            'collaboration.join requires viewerId when auth is disabled',
          );
          return;
        }
        if (authIdentity != null &&
            clientViewerId != null &&
            clientViewerId.isNotEmpty &&
            clientViewerId != authIdentity) {
          _logWarning(
            '[COLLAB] Socket attempted to claim viewerId=$clientViewerId '
            'but authenticated as ${ctx.redactBearer(authIdentity)}; '
            'substituting authenticated identity.',
            fields: {
              'attemptedViewerId': clientViewerId,
              'authenticatedViewerId': authIdentity,
              'event': 'collaboration_join_impersonation_attempt',
            },
          );
        }
        _socketViewerIds[socket] = effectiveViewerId;
        collaborationManager.upsertViewer(effectiveViewerId, name);
        return;
      case EventSocketFrameType.collaborationLeave:
        // A socket removes only the viewer it joined as.
        final viewerId =
            _socketViewerIds.remove(socket) ??
            authIdentity ??
            CollaborationLeaveFrame.fromJson(data).viewerId;
        if (viewerId != null) {
          collaborationManager.removeViewer(viewerId);
        }
        return;
      default:
        final type = data['type'] as String?;
        _sendError(
          socket,
          'Unknown collaboration message type: '
          '${type ?? '(missing "type")'}',
        );
        return;
    }
  }

  void _sendError(WebSocketChannel socket, String message) {
    socket.sink.add(jsonEncode(EventSocketErrorFrame(message).toJson()));
  }

  /// Cancels every socket listener, closes every socket and publishes the
  /// count of none.
  Future<void> closeAll() async {
    final subscriptions = _socketSubscriptions.values.toList();
    _socketSubscriptions.clear();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    for (final socket in List.of(_sockets)) {
      await socket.sink.close();
    }
    _socketViewerIds.clear();
    _socketAuthIdentities.clear();
    _socketLastSeenAt.clear();
    _sockets.clear();
    _publishConnectedClientCount();
  }
}
