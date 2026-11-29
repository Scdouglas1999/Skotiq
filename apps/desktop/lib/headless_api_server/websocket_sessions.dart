part of '../headless_api_server.dart';

extension _HeadlessApiServerWebSocketSessions on HeadlessApiServer {
  /// Upgrade wrapper that captures the query parameters off the original
  /// request before shelf_web_socket strips them. The replay logic lives
  /// here so it runs BEFORE the socket is added to [_sockets] and starts
  /// receiving live events (otherwise replay vs live would interleave).
  void _handleWebSocketWithQuery(
    WebSocketChannel socket,
    Map<String, String> query,
    String? authIdentity, {
    required bool adminAccess,
  }) {
    _socketAuthIdentities[socket] = authIdentity;
    if (adminAccess) _adminSockets.add(socket);
    // replay on reconnect. Accept `?since=<int>&instance=<uuid>`. If
    // both are valid AND the instance matches AND the seq is within the
    // ring buffer's covered range, replay the missed events BEFORE
    // attaching the live broadcast stream. Otherwise send a
    // `resync_required` advisory so the client can decide how to recover.
    final sinceStr = query['since'];
    final instance = query['instance'];
    if (sinceStr != null && sinceStr.isNotEmpty) {
      final since = int.tryParse(sinceStr);
      if (since == null) {
        // Malformed since= — treat as a fresh subscribe to avoid leaking
        // information about the seq cursor; log a warning.
        _logWarning(
          'WS upgrade with malformed ?since=$sinceStr; '
          'falling back to live-only subscription',
        );
      } else if (instance != null && instance != _serverInstanceId) {
        _sendResyncRequired(socket, reason: 'instance_changed');
      } else {
        final replay = _eventReplayBuffer.eventsSince(since);
        if (replay == null) {
          _sendResyncRequired(socket, reason: 'missed_too_many');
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

  /// Send the `resync_required` advisory frame and let the client decide
  /// (call snapshot, drop cached state, etc.). The socket is NOT closed;
  /// the live stream continues so the client can keep receiving fresh
  /// events while it rehydrates.
  void _sendResyncRequired(WebSocketChannel socket, {required String reason}) {
    try {
      socket.sink.add(
        jsonEncode({
          'type': 'resync_required',
          'reason': reason,
          'currentSeq': _eventSeq,
          'currentInstance': _serverInstanceId,
          if (_eventReplayBuffer.oldestSeq != null)
            'oldestRetainedSeq': _eventReplayBuffer.oldestSeq,
        }),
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
        jsonEncode({
          'type': 'collaboration_state',
          'state': _collaborationManager.state.toJson(),
        }),
      );
    } catch (e) {
      _logWarning('Initial WebSocket send failed: $e');
      _removeWebSocket(socket);
      unawaited(socket.sink.close());
      return;
    }

    _socketSubscriptions[socket] = socket.stream.listen(
      (message) {
        // Handle incoming messages (e.g. pings)
        try {
          _socketLastSeenAt[socket] = DateTime.now();
          final data = jsonDecode(message) as Map<String, dynamic>;
          if (data['type'] == 'ping') {
            socket.sink.add(
              jsonEncode({
                'type': 'pong',
                'timestamp': DateTime.now().toUtc().toIso8601String(),
              }),
            );
          } else if (data['type'] == 'pong') {
            return;
          } else {
            _handleCollaborationSocketMessage(socket, data);
          }
        } on Object catch (e) {
          // Why: malformed inbound socket frame must not tear down the socket
          // listener — the remote client may recover on the next frame. We
          // log the parse error so a flood of malformed frames is visible in
          // diagnostics; we deliberately do NOT close the socket here because
          // that's `onError`'s job.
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
          socket.sink.add(
            jsonEncode({
              'type': 'ping',
              'timestamp': now.toUtc().toIso8601String(),
            }),
          );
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
    final type = data['type'] as String?;
    // The socket's viewer is the digest of the token that opened it; only a
    // server run without authentication takes the client's viewerId.
    final authIdentity = _socketAuthIdentities[socket];
    switch (type) {
      case 'collaboration.join':
        final clientViewerId = data['viewerId'] as String?;
        final name = data['name'] as String?;
        if (name == null || name.isEmpty) {
          socket.sink.add(
            jsonEncode({
              'type': 'error',
              'message': 'collaboration.join requires a name',
            }),
          );
          return;
        }
        // A different client viewerId is logged as an impersonation attempt
        // and replaced, not refused.
        final effectiveViewerId = authIdentity ?? clientViewerId;
        if (effectiveViewerId == null || effectiveViewerId.isEmpty) {
          socket.sink.add(
            jsonEncode({
              'type': 'error',
              'message':
                  'collaboration.join requires viewerId when auth is disabled',
            }),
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
      case 'collaboration.leave':
        // A socket removes only the viewer it joined as.
        final viewerId =
            _socketViewerIds.remove(socket) ??
            authIdentity ??
            (data['viewerId'] as String?);
        if (viewerId != null) {
          _collaborationManager.removeViewer(viewerId);
        }
        return;
      default:
        socket.sink.add(
          jsonEncode({
            'type': 'error',
            'message':
                'Unknown collaboration message type: '
                '${type ?? '(missing "type")'}',
          }),
        );
        return;
    }
  }
}
