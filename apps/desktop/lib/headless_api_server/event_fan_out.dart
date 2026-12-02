/// The host's event fan-out: every event is stamped with the next sequence
/// number and this server's instance id, kept for socket replay and the night
/// log, and sent to the event sockets and the run-watch feed. Push
/// notifications go to the sockets, the LAN broadcaster and cellular
/// delivery.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skotiq_astro/skotiq_astro.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/utils.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../headless_api/event_replay_buffer.dart';
import '../headless_api/night_event_log.dart';
import 'socket_hub.dart';

/// Sends the host's events and push notifications to its clients.
class EventFanOut {
  EventFanOut({
    required this.container,
    required this.hub,
    required this.collaborationManager,
    required this.serverInstanceId,
    required int replayCapacity,
    required String Function() serverFingerprint,
    LanPushBroadcaster? lanPushBroadcaster,
    RemotePushDelivery? remotePushDelivery,
  }) : _serverFingerprint = serverFingerprint,
       _lanPushBroadcaster = lanPushBroadcaster,
       _remotePushDelivery = remotePushDelivery,
       eventReplayBuffer = EventReplayBuffer(capacity: replayCapacity);

  final ProviderContainer container;
  final EventSocketHub hub;
  final LiveCollaborationSessionManager collaborationManager;

  /// Random id of this server instance, stamped on every outbound event and
  /// returned by /api/info. A client reads a change as a restart and drops
  /// its seq cursor.
  final String serverInstanceId;
  final String Function() _serverFingerprint;

  /// Monotonic event sequence number; the first broadcast event is 1.
  int eventSeq = 0;

  /// Recently broadcast events, replayed to a reconnecting socket.
  final EventReplayBuffer eventReplayBuffer;
  final NightEventLog nightEventLog = NightEventLog();

  /// The run-watch SSE fan-out. Made with the handlers, so the run-watch
  /// handler keeps its stream across a stop/start pair; closed at stop.
  StreamController<SkotiqEvent>? runWatchEventBroadcast;

  StreamSubscription? _eventSubscription;
  StreamSubscription? _collaborationSubscription;
  StreamSubscription? _catalogUpdateSubscription;
  StreamSubscription<CatalogEvent>? _catalogEventSubscription;

  /// Only a GUI host wires a push stream: it forwards PushNotificationService
  /// alerts (sequence failures, weather aborts) to paired phones as their own
  /// socket messages. A headless host has no on-device notifications.
  StreamSubscription? _pushNotificationSubscription;

  /// LAN UDP broadcaster: every push also goes out as a datagram so a phone
  /// whose socket dropped still gets the alert. Null when the server is bound
  /// loopback-only (no LAN to broadcast on).
  LanPushBroadcaster? _lanPushBroadcaster;

  /// Cellular delivery (FCM/APNs). The base implementations throw
  /// [UnimplementedError] until an operator wires the cloud-side
  /// configuration; see
  /// `docs/remote-control.md#critical-push-notifications-fcm-apns`.
  RemotePushDelivery? _remotePushDelivery;

  LanPushBroadcaster? get lanPushBroadcaster => _lanPushBroadcaster;
  RemotePushDelivery? get remotePushDelivery => _remotePushDelivery;

  LoggingService get _logger => container.read(loggingServiceProvider);

  void _logInfo(String message, {Map<String, Object?>? fields}) =>
      _logger.info(message, source: 'HeadlessApiServer', fields: fields);
  void _logWarning(String message, {Map<String, Object?>? fields}) =>
      _logger.warning(message, source: 'HeadlessApiServer', fields: fields);
  void _logError(String message, {Map<String, Object?>? fields}) =>
      _logger.error(message, source: 'HeadlessApiServer', fields: fields);

  /// Sends [socket] the events it missed since the `?since=<seq>` of
  /// [query], or a [ResyncRequiredFrame] when they cannot be replayed (an
  /// `?instance=` of another server instance, or more missed than kept).
  void catchUp(WebSocketChannel socket, Map<String, String> query) {
    final sinceStr = query['since'];
    final instance = query['instance'];
    if (sinceStr == null || sinceStr.isEmpty) return;
    final since = int.tryParse(sinceStr);
    if (since == null) {
      _logWarning(
        'WS upgrade with malformed ?since=$sinceStr; '
        'falling back to live-only subscription',
      );
    } else if (instance != null && instance != serverInstanceId) {
      _sendResyncRequired(socket, ResyncReason.instanceChanged);
    } else {
      final replay = eventReplayBuffer.eventsSince(since);
      if (replay == null) {
        _sendResyncRequired(socket, ResyncReason.missedTooMany);
      } else {
        for (final ev in replay) {
          final encoded = _encodeStampedEventForWire(ev, replay: true);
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

  /// The socket stays open, so the client keeps live events while it
  /// refetches its state.
  void _sendResyncRequired(WebSocketChannel socket, ResyncReason reason) {
    try {
      socket.sink.add(
        jsonEncode(
          ResyncRequiredFrame.of(
            reason,
            currentSeq: eventSeq,
            currentInstance: serverInstanceId,
            oldestRetainedSeq: eventReplayBuffer.oldestSeq,
          ).toJson(),
        ),
      );
    } catch (e) {
      _logWarning('Error sending resync_required to socket: $e');
    }
  }

  /// Broadcast an event to all connected event sockets.
  ///
  /// Each event is stamped with the next `seq` and the server-instance id and
  /// added to the replay buffer and night log before the fan-out, so SSE and
  /// snapshot readers see it even with no socket open. A map is read as an
  /// event first. Returns the stamped event, so the run-watch fan-out carries
  /// the same `seq`; null for a payload that is not an event, which is sent
  /// as it is and never sequenced.
  SkotiqEvent? broadcastEvent(dynamic event) {
    final stamped = _stampEventForBroadcast(event);
    if (stamped == null) {
      _emitRawEvent(event);
      return null;
    }
    eventReplayBuffer.append(stamped);
    nightEventLog.append(stamped);
    _emitStampedEvent(stamped);
    return stamped;
  }

  /// [raw] (a SkotiqEvent, or a Map read as one) stamped with the next
  /// sequence number and the server-instance id; null when it is neither.
  SkotiqEvent? _stampEventForBroadcast(dynamic raw) {
    SkotiqEvent? base;
    if (raw is SkotiqEvent) {
      base = raw;
    } else if (raw is Map<String, dynamic>) {
      try {
        base = SkotiqEvent.fromWireJson(raw);
      } on FormatException {
        return null;
      }
    } else {
      return null;
    }

    eventSeq += 1;
    return base.copyWith(seq: eventSeq, serverInstanceId: serverInstanceId);
  }

  void _emitStampedEvent(SkotiqEvent stamped) {
    if (hub.isEmpty) return;
    final jsonEvent = _encodeStampedEventForWire(stamped);
    if (jsonEvent == null) return;
    hub.sendToAll(jsonEvent, 'Error broadcasting to socket');
  }

  /// [stamped] in the socket's event envelope; null when it would not encode
  /// (logged).
  String? _encodeStampedEventForWire(
    SkotiqEvent stamped, {
    bool replay = false,
  }) {
    try {
      final json = stamped.toJson();
      return jsonEncode(
        _eventJsonSafe(eventSocketEventFrame(json, replay: replay)),
      );
    } catch (e) {
      _logError('Error encoding event for broadcast: $e');
      return null;
    }
  }

  /// A payload that is not an event goes out as it is, never sequenced or
  /// kept for replay.
  void _emitRawEvent(dynamic event) {
    if (hub.isEmpty) return;
    String jsonEvent;
    try {
      if (event is Map<String, dynamic>) {
        jsonEvent = jsonEncode(_eventJsonSafe(eventSocketEventFrame(event)));
      } else {
        jsonEvent = jsonEncode(_eventJsonSafe(event));
      }
    } catch (e) {
      _logError('Error encoding non-event payload for broadcast: $e');
      return;
    }
    hub.sendToAll(jsonEvent, 'Error broadcasting non-event payload');
  }

  /// Recursively make bridge-originated payloads safe for `dart:convert`.
  /// flutter_rust_bridge maps Rust u64/i64 values nested in event data to
  /// Dart BigInt; jsonEncode cannot serialize those values directly.
  Object? _eventJsonSafe(Object? value) {
    if (value is BigInt) {
      final maxSafeInteger = BigInt.from(9007199254740991);
      if (value >= -maxSafeInteger && value <= maxSafeInteger) {
        return value.toInt();
      }
      return value.toString();
    }
    if (value is Map) {
      return value.map(
        (key, nested) => MapEntry(key.toString(), _eventJsonSafe(nested)),
      );
    }
    if (value is Iterable) {
      return value.map(_eventJsonSafe).toList(growable: false);
    }
    return value;
  }

  void _broadcastCollaborationState(LiveCollaborationState state) {
    if (hub.isEmpty) return;
    final payload = jsonEncode(CollaborationStateFrame(state).toJson());
    hub.sendToAll(payload, 'Error broadcasting collaboration state');
  }

  /// [event] to the run-watch SSE fan-out. A failure there never reaches the
  /// event source the socket path depends on.
  void _toRunWatch(SkotiqEvent event, String failure) {
    final ctrl = runWatchEventBroadcast;
    if (ctrl != null && !ctrl.isClosed) {
      try {
        ctrl.add(event);
      } catch (e) {
        _logWarning('$failure: $e');
      }
    }
  }

  /// Starts forwarding the host's event sources: backend events (an
  /// equipment event also runs [onEquipmentEvent]), sequence catalog updates,
  /// host mutations, catalog manager events and collaboration state.
  void subscribeSources({required void Function() onEquipmentEvent}) {
    _subscribeToBackendEvents(onEquipmentEvent);
    _subscribeToSequenceCatalogUpdates();
    _subscribeToHostMutationEvents();
    _subscribeToCatalogManagerEvents();
    _collaborationSubscription = collaborationManager.stream.listen(
      _broadcastCollaborationState,
    );
  }

  void _subscribeToSequenceCatalogUpdates() {
    _catalogUpdateSubscription?.cancel();
    _catalogUpdateSubscription = container
        .read(sequenceCatalogUpdateBusProvider)
        .stream
        .listen((update) {
          broadcastEvent(update.toSkotiqEvent());
        });
  }

  void _subscribeToHostMutationEvents() {
    final mutations = container.read(hostMutationEventHubProvider);
    mutations.wsBroadcast = (event) {
      final stamped = broadcastEvent(event);
      // The STAMPED copy, so the run-watch feed carries the same server `seq`
      // and instance id the socket path does — the pair its feed de-dup keys
      // on. Raw only when stamping declined (a non-event payload).
      _toRunWatch(
        stamped ?? event,
        '[run-watch] host-mutation SSE fan-out failed',
      );
    };
  }

  /// [CatalogManager.events] onto the event stream in the `catalog`
  /// category, also for catalog work started from the local GUI.
  void _subscribeToCatalogManagerEvents() {
    _catalogEventSubscription?.cancel();
    _catalogEventSubscription = container
        .read(catalogManagerProvider)
        .events
        .listen(
          (event) {
            final severity = switch (event.eventType) {
              'CatalogDownloadFailed' => EventSeverity.error,
              'CatalogVerified' =>
                (event.data['ok'] == true)
                    ? EventSeverity.info
                    : EventSeverity.warning,
              _ => EventSeverity.info,
            };
            broadcastEvent(
              SkotiqEvent(
                timestamp: DateTime.now().millisecondsSinceEpoch,
                severity: severity,
                category: EventCategory.catalog,
                eventType: event.eventType,
                data: Map<String, dynamic>.from(event.data),
              ),
            );
          },
          onError: (Object e, _) {
            _logWarning('[catalog] event stream error: $e');
          },
        );
  }

  void _subscribeToBackendEvents(void Function() onEquipmentEvent) {
    try {
      final backend = container.read(backendProvider);
      _eventSubscription = backend.eventStream.listen((event) {
        // A device changed: a status read from before it is stale.
        if (event.category == EventCategory.equipment) {
          onEquipmentEvent();
        }
        final stamped = broadcastEvent(event);
        // The STAMPED copy, so the run-watch feed de-dups on the same `seq`
        // and instance id as the socket path; raw only when stamping declined.
        _toRunWatch(stamped ?? event, '[run-watch] SSE fan-out add failed');
      });
    } catch (e) {
      _logError('[API] Failed to subscribe to backend events: $e');
    }
  }

  /// Stops forwarding every source, the push stream included, and stops the
  /// LAN broadcaster and cellular delivery this server was given.
  Future<void> stopSources() async {
    container.read(hostMutationEventHubProvider).wsBroadcast = null;
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    await _catalogUpdateSubscription?.cancel();
    _catalogUpdateSubscription = null;
    // So the manager's controller can finish flushing on disposal.
    await _catalogEventSubscription?.cancel();
    _catalogEventSubscription = null;
    await _collaborationSubscription?.cancel();
    _collaborationSubscription = null;
    await _pushNotificationSubscription?.cancel();
    _pushNotificationSubscription = null;
    // The broadcaster's sockets were bound by this server's start, so the
    // caller that handed it over expects them closed when the server stops.
    final lanBroadcaster = _lanPushBroadcaster;
    _lanPushBroadcaster = null;
    if (lanBroadcaster != null) {
      await lanBroadcaster.stop();
    }
    final remote = _remotePushDelivery;
    _remotePushDelivery = null;
    if (remote != null) {
      await remote.dispose();
    }
  }

  /// Closes the run-watch fan-out, which disconnects every SSE client.
  Future<void> closeRunWatch() async {
    final ctrl = runWatchEventBroadcast;
    runWatchEventBroadcast = null;
    if (ctrl != null && !ctrl.isClosed) {
      await ctrl.close();
    }
  }

  /// Forward push notifications from a [PushNotificationService] stream to all
  /// connected sockets, verbatim (the service emits the
  /// `type: 'push_notification'` envelope), so the phone shows them as system
  /// notifications instead of UI updates. Each one also goes to the LAN
  /// broadcaster (which filters by severity and signs its own frame, see
  /// lan_push_frame.dart) and cellular delivery, so a phone whose socket
  /// dropped still wakes. Subscribing again replaces the last subscription.
  void setPushNotificationStream(
    Stream<Map<String, dynamic>> notificationStream,
  ) {
    _pushNotificationSubscription?.cancel();
    _pushNotificationSubscription = notificationStream.listen(
      (notification) {
        if (!hub.isEmpty) {
          final String encoded;
          try {
            encoded = jsonEncode(notification);
          } catch (e) {
            _logWarning('Error encoding push notification: $e');
            return;
          }
          hub.sendToAll(encoded, 'Error broadcasting push notification');
        }

        final broadcaster = _lanPushBroadcaster;
        final remote = _remotePushDelivery;
        if (broadcaster == null && remote == null) {
          return;
        }
        final frame = _buildPushFrameFromNotification(notification);
        if (frame == null) {
          return;
        }
        if (broadcaster != null && broadcaster.isStarted) {
          // The broadcaster logs its own failures.
          unawaited(broadcaster.sendCriticalPush(frame));
        }
        if (remote != null) {
          unawaited(_deliverRemotePush(remote, frame));
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _logError('Push notification stream error: $error');
      },
    );
  }

  /// A `push_notification` envelope as a [PushNotificationFrame]; null (and
  /// logged) when it has no title or body.
  PushNotificationFrame? _buildPushFrameFromNotification(
    Map<String, dynamic> notification,
  ) {
    final title = notification['title'];
    final body = notification['body'];
    final priority = notification['priority'];
    final eventType = notification['eventType'];
    final category = notification['category'];
    final deepLink = notification['deepLink'];
    final sourceEvent = notification['sourceEvent'];
    final timestamp = notification['timestamp'];
    if (title is! String || body is! String) {
      _logWarning(
        'Push notification missing title/body — skipping LAN fan-out',
        fields: {'envelope_keys': notification.keys.toList()},
      );
      return null;
    }
    // PushNotificationPriority labels onto the frame's severity words; the
    // broadcaster's severity filter (critical-only by default) drops the
    // lower tiers.
    final severity = switch (priority) {
      'critical' => 'critical',
      'high' => 'warning',
      _ => 'info',
    };
    final eventDeviceMap = <String, Object?>{};
    if (eventType is String) eventDeviceMap['eventType'] = eventType;
    if (category is String) eventDeviceMap['category'] = category;
    // The tap payload, when the producer supplied one. Carried on the LAN/FCM
    // copies as well as the WebSocket copy, so a push that arrives over the
    // UDP path opens the same screen as the one that arrives over the socket.
    if (deepLink is String && deepLink.isNotEmpty) {
      eventDeviceMap['deepLink'] = deepLink;
    }
    if (sourceEvent is String) eventDeviceMap['sourceEvent'] = sourceEvent;
    final ts = timestamp is int
        ? DateTime.fromMillisecondsSinceEpoch(timestamp)
        : DateTime.now();
    return PushNotificationFrame(
      id: const Uuid().v4(),
      severity: severity,
      title: title,
      body: body,
      data: eventDeviceMap,
      timestamp: ts,
      serverFingerprint: _serverFingerprint(),
    );
  }

  Future<void> _deliverRemotePush(
    RemotePushDelivery remote,
    PushNotificationFrame frame,
  ) async {
    try {
      await remote.deliver(frame);
    } on UnimplementedError catch (e) {
      // A delivery with no cloud credentials wired: logged at info so the
      // missing setup shows without filling the error log.
      _logInfo('Remote push delivery not configured: $e');
    } catch (e, st) {
      _logWarning('Remote push delivery failed: $e\n$st');
    }
  }

  /// Replaces the LAN push broadcaster, so its lifetime follows the GUI's
  /// setting. Null disables it.
  void setLanPushBroadcaster(LanPushBroadcaster? broadcaster) {
    _lanPushBroadcaster = broadcaster;
  }

  /// Sets the remote (FCM/APNs) delivery. A delivery without credentials
  /// throws until set up, and that is logged as "not configured".
  void setRemotePushDelivery(RemotePushDelivery? delivery) {
    _remotePushDelivery = delivery;
  }
}
