// Persistent MQTT 3.1.1 session for Home Assistant discovery.
//
// The notification MqttTransport is deliberately connect-publish-
// disconnect and PUBLISH-only; HA discovery needs the opposite: one
// long-lived session with
//   * a last-will (availability "offline") registered at CONNECT,
//   * retained PUBLISHes for discovery configs + states (QoS 0),
//   * SUBSCRIBE + incoming PUBLISH dispatch for command topics,
//   * PINGREQ keepalive so the broker doesn't drop us.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../models/notification/transport_configs.dart';
import '../notification/transports/mqtt_codec.dart';
import '../notification/transports/mqtt_transport.dart' show MqttSocketOpener;
import '../../utils/logging_service.dart';

Future<Socket> _defaultOpener(String host, int port, bool useTls) {
  if (useTls) return SecureSocket.connect(host, port);
  return Socket.connect(host, port);
}

/// Incoming application message from a subscribed topic.
typedef HaMqttMessageHandler = void Function(String topic, String payload);

class HaMqttSessionClient {
  final MqttTransportConfig broker;
  final String clientId;
  final String willTopic;
  final String willPayload;
  final HaMqttMessageHandler? onMessage;

  /// Fired once when the session drops (socket error/close). The owner
  /// is responsible for reconnecting.
  final void Function()? onDisconnected;

  final MqttSocketOpener _open;
  final Duration _connectTimeout;
  static const _keepAlive = Duration(seconds: 60);

  Socket? _socket;
  StreamSubscription<List<int>>? _subscription;
  final MqttFrameReader _reader = MqttFrameReader();
  Completer<MqttFrame>? _handshakeWaiter;
  Timer? _pingTimer;
  bool _connected = false;
  bool _closing = false;
  int _nextPacketId = 1;

  HaMqttSessionClient({
    required this.broker,
    required this.clientId,
    required this.willTopic,
    this.willPayload = 'offline',
    this.onMessage,
    this.onDisconnected,
    MqttSocketOpener? opener,
    Duration connectTimeout = const Duration(seconds: 10),
  }) : _open = opener ?? _defaultOpener,
       _connectTimeout = connectTimeout;

  bool get isConnected => _connected;

  Future<void> connect() async {
    if (_connected) return;
    _closing = false;
    final socket = await _open(
      broker.host,
      broker.port,
      broker.useTls,
    ).timeout(_connectTimeout);
    _socket = socket;
    _reader.clear();
    _subscription = socket.listen(
      _onData,
      onError: (Object e) {
        _handleDrop(e);
      },
      onDone: () {
        _handleDrop(StateError('MQTT socket closed'));
      },
    );

    _handshakeWaiter = Completer<MqttFrame>();
    socket.add(
      MqttCodec.connect(
        clientId: clientId.isEmpty ? 'skotiq_ha' : clientId,
        keepAliveSeconds: _keepAlive.inSeconds,
        username: broker.username,
        password: broker.password,
        // Availability stays retained so Home Assistant sees "offline".
        will: MqttWill(topic: willTopic, payload: willPayload, retain: true),
      ),
    );
    final connack = await _handshakeWaiter!.future.timeout(_connectTimeout);
    _handshakeWaiter = null;
    if (connack.type != 2) {
      throw Exception('Expected CONNACK, got packet type ${connack.type}');
    }
    if (connack.body.length < 2 || connack.body[1] != 0) {
      final rc = connack.body.length >= 2
          ? connack.body[1].toRadixString(16)
          : '??';
      throw Exception('MQTT broker rejected CONNECT (rc=0x$rc)');
    }
    _connected = true;
    _pingTimer = Timer.periodic(
      Duration(seconds: _keepAlive.inSeconds ~/ 2),
      (_) => _sendPing(),
    );
  }

  void publish(String topic, String payload, {bool retain = false}) {
    final socket = _socket;
    if (!_connected || socket == null) {
      throw StateError('MQTT session not connected');
    }
    // QoS 0 PUBLISH; retained for discovery configs + state topics so
    // HA restarts pick everything back up without a republish cycle.
    socket.add(
      MqttCodec.publish(
        topic: topic,
        payload: utf8.encode(payload),
        retain: retain,
      ),
    );
  }

  void subscribe(String topicFilter) {
    final socket = _socket;
    if (!_connected || socket == null) {
      throw StateError('MQTT session not connected');
    }
    final packetId = _nextPacketId++;
    if (_nextPacketId > 0xffff) _nextPacketId = 1;
    socket.add(
      MqttCodec.subscribe(packetId: packetId, topicFilter: topicFilter),
    );
    // SUBACK is consumed and dropped in _dispatch; QoS 0 commands don't
    // need confirmation bookkeeping.
  }

  /// Graceful shutdown: the caller should publish its "offline"
  /// availability first (the LWT only fires on ungraceful drops).
  Future<void> disconnect() async {
    _closing = true;
    _connected = false;
    _pingTimer?.cancel();
    _pingTimer = null;
    final socket = _socket;
    _socket = null;
    final sub = _subscription;
    _subscription = null;
    if (socket != null) {
      try {
        socket.add(MqttCodec.disconnect);
        await socket.flush();
        await socket.close();
      } catch (_) {
        /* already gone */
      }
    }
    await sub?.cancel();
  }

  void _onData(List<int> bytes) {
    try {
      _reader.add(bytes, (frame) => _dispatch(frame.firstByte, frame.body));
    } on FormatException catch (e) {
      _handleDrop(e);
    }
  }

  void _dispatch(int firstByte, Uint8List body) {
    final type = (firstByte >> 4) & 0x0f;
    switch (type) {
      case 2: // CONNACK
        _handshakeWaiter?.complete(MqttFrame(firstByte, body));
        break;
      case 3: // PUBLISH (incoming command)
        _handleIncomingPublish(firstByte, body);
        break;
      case 9: // SUBACK
      case 13: // PINGRESP
        break;
      default:
        // QoS 0 everywhere: nothing else is expected; ignore.
        break;
    }
  }

  void _handleIncomingPublish(int firstByte, Uint8List body) {
    if (body.length < 2) return;
    final topicLen = (body[0] << 8) | body[1];
    if (body.length < 2 + topicLen) return;
    final topic = utf8.decode(
      body.sublist(2, 2 + topicLen),
      allowMalformed: true,
    );
    var offset = 2 + topicLen;
    final qos = (firstByte >> 1) & 0x03;
    if (qos > 0) {
      // Skip the packet id; we subscribed at QoS 0 so brokers should
      // downgrade, but be tolerant of ones that don't.
      offset += 2;
    }
    if (offset > body.length) return;
    final payload = utf8.decode(body.sublist(offset), allowMalformed: true);
    try {
      onMessage?.call(topic, payload);
    } catch (e) {
      Log.warning(
        '[HomeAssistant/MQTT] Command handler failed: $e',
        source: 'HaMqttSessionClient',
        error: e,
      );
    }
  }

  void _sendPing() {
    final socket = _socket;
    if (!_connected || socket == null) return;
    try {
      socket.add(MqttCodec.pingRequest);
    } catch (e) {
      _handleDrop(e);
    }
  }

  void _handleDrop(Object error) {
    if (_closing) return;
    final wasConnected = _connected;
    _connected = false;
    _pingTimer?.cancel();
    _pingTimer = null;
    _handshakeWaiter?.completeError(error);
    _handshakeWaiter = null;
    final socket = _socket;
    _socket = null;
    _subscription?.cancel();
    _subscription = null;
    if (socket != null) {
      try {
        socket.destroy();
      } catch (_) {
        /* best effort */
      }
    }
    if (wasConnected) {
      Log.warning(
        '[HomeAssistant/MQTT] Session dropped: $error',
        source: 'HaMqttSessionClient',
      );
      onDisconnected?.call();
    }
  }
}
