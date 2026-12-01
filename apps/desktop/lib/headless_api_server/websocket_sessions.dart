part of '../headless_api_server.dart';

extension _HeadlessApiServerWebSocketSessions on HeadlessApiServer {
  /// Opens an event socket. A reconnect naming `?since=<seq>&instance=<id>`
  /// first gets the events it missed, or a [ResyncRequiredFrame] when they
  /// cannot be replayed, before the socket joins the live fan-out, so replayed
  /// and live events never interleave.
  void _handleWebSocketWithQuery(
    WebSocketChannel socket,
    Map<String, String> query,
    String? authIdentity, {
    required bool adminAccess,
  }) {
    _socketAuthIdentities[socket] = authIdentity;
    if (adminAccess) _adminSockets.add(socket);
    final sinceStr = query['since'];
    final instance = query['instance'];
    if (sinceStr != null && sinceStr.isNotEmpty) {
      final since = int.tryParse(sinceStr);
      if (since == null) {
        _logWarning(
          'WS upgrade with malformed ?since=$sinceStr; '
          'falling back to live-only subscription',
        );
      } else if (instance != null && instance != _serverInstanceId) {
        _sendResyncRequired(socket, ResyncReason.instanceChanged);
      } else {
        final replay = _eventReplayBuffer.eventsSince(since);
        if (replay == null) {
          _sendResyncRequired(socket, ResyncReason.missedTooMany);
        } else {
          for (final ev in replay) {
            final encoded = _encodeStampedEventForWire(
              _eventFor(socket, ev),
              replay: true,
            );
            if (encoded == null) continue;
            try {
              socket.sink.add(encoded);
            } catch (e) {
              _logWarning('Error replaying event to socket: $e');
              break;
            }
          }
        }
      }
    }

    _handleWebSocket(socket, null);
  }

  /// The socket stays open, so the client keeps live events while it
  /// refetches its state.
  void _sendResyncRequired(WebSocketChannel socket, ResyncReason reason) {
    try {
      socket.sink.add(
        jsonEncode(
          ResyncRequiredFrame.of(
            reason,
            currentSeq: _eventSeq,
            currentInstance: _serverInstanceId,
            oldestRetainedSeq: _eventReplayBuffer.oldestSeq,
          ).toJson(),
        ),
      );
    } catch (e) {
      _logWarning('Error sending resync_required to socket: $e');
    }
  }

  void _handleWebSocket(WebSocketChannel socket, String? protocol) {
    _sockets.add(socket);
    _socketLastSeenAt[socket] = DateTime.now();
    _publishConnectedClientCount();
    _ensureWebSocketHeartbeatTimer();
    _logInfo('New WebSocket connection');
    try {
      socket.sink.add(
        jsonEncode(
          CollaborationStateFrame(_collaborationManager.state).toJson(),
        ),
      );
    } catch (e) {
      _logWarning('Initial WebSocket send failed: $e');
      _removeWebSocket(socket);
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
              _handleCollaborationSocketMessage(socket, data);
          }
        } on Object catch (e) {
          // A malformed frame is logged and skipped; the socket stays open.
          _logWarning('WebSocket inbound frame parse failed: $e');
        }
      },
      onDone: () {
        _removeWebSocket(socket);
        _logInfo('WebSocket disconnected');
      },
      onError: (error) {
        _removeWebSocket(socket);
        _logWarning('WebSocket error: $error');
      },
    );
  }

  void _removeWebSocket(WebSocketChannel socket) {
    final viewerId = _socketViewerIds.remove(socket);
    if (viewerId != null) {
      _collaborationManager.removeViewer(viewerId);
    }
    final linked = _socketAuthIdentities.containsKey(socket);
    final authIdentity = _socketAuthIdentities.remove(socket);
    _adminSockets.remove(socket);
    _socketLastSeenAt.remove(socket);
    final subscription = _socketSubscriptions.remove(socket);
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    _sockets.remove(socket);
    _publishConnectedClientCount();
    if (_sockets.isEmpty) {
      _webSocketHeartbeatTimer?.cancel();
      _webSocketHeartbeatTimer = null;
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

  void _ensureWebSocketHeartbeatTimer() {
    if (webSocketHeartbeatInterval <= Duration.zero ||
        _webSocketHeartbeatTimer != null) {
      return;
    }

    _webSocketHeartbeatTimer = Timer.periodic(webSocketHeartbeatInterval, (_) {
      final now = DateTime.now();
      for (final socket in List.of(_sockets)) {
        final lastSeenAt = _socketLastSeenAt[socket];
        if (lastSeenAt != null &&
            now.difference(lastSeenAt) > webSocketHeartbeatTimeout) {
          _logWarning('Closing stale WebSocket after heartbeat timeout');
          _removeWebSocket(socket);
          unawaited(socket.sink.close());
          continue;
        }

        try {
          socket.sink.add(jsonEncode(EventSocketHeartbeat.ping(now).toJson()));
        } catch (e) {
          _logWarning('WebSocket heartbeat failed: $e');
          _removeWebSocket(socket);
          unawaited(socket.sink.close());
        }
      }
    });
  }

  void _handleCollaborationSocketMessage(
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
          _sendSocketError(socket, 'collaboration.join requires a name');
          return;
        }
        // A different client viewerId is logged as an impersonation attempt
        // and replaced, not refused.
        final effectiveViewerId = authIdentity ?? clientViewerId;
        if (effectiveViewerId == null || effectiveViewerId.isEmpty) {
          _sendSocketError(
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
            'but authenticated as ${HeadlessApiServer._redactBearer(authIdentity)}; '
            'substituting authenticated identity.',
            fields: {
              'attemptedViewerId': clientViewerId,
              'authenticatedViewerId': authIdentity,
              'event': 'collaboration_join_impersonation_attempt',
            },
          );
        }
        _socketViewerIds[socket] = effectiveViewerId;
        _collaborationManager.upsertViewer(effectiveViewerId, name);
        return;
      case EventSocketFrameType.collaborationLeave:
        // A socket removes only the viewer it joined as.
        final viewerId =
            _socketViewerIds.remove(socket) ??
            authIdentity ??
            CollaborationLeaveFrame.fromJson(data).viewerId;
        if (viewerId != null) {
          _collaborationManager.removeViewer(viewerId);
        }
        return;
      default:
        final type = data['type'] as String?;
        _sendSocketError(
          socket,
          'Unknown collaboration message type: '
          '${type ?? '(missing "type")'}',
        );
        return;
    }
  }

  void _sendSocketError(WebSocketChannel socket, String message) {
    socket.sink.add(jsonEncode(EventSocketErrorFrame(message).toJson()));
  }
}
