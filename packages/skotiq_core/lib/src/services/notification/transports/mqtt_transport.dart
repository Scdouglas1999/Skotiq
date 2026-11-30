// MQTT 3.1.1 PUBLISH-only transport.
//
// Hand-rolled because nothing here subscribes: one short JSON message per
// notification, then disconnect. A full mqtt_client package would add several
// hundred KB of dependencies for behaviour this transport does not use. The
// frame format implemented is the small subset of MQTT 3.1.1 §3.1 CONNECT /
// §3.3 PUBLISH / §3.14 DISCONNECT:
//
//     CONNECT  -> server CONNACK (success = 0x00)
//     PUBLISH  (QoS 0 fire-and-forget — no PUBACK round trip)
//     PUBLISH  (QoS 1 -> server PUBACK; we wait for it)
//     DISCONNECT
//
// QoS 2 is intentionally not implemented; a user choice of 2 downgrades to 1
// (logged) because the multi-message PUBREC/PUBREL/PUBCOMP handshake adds
// latency this transport does not need.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../models/notification/notification_categories.dart';
import '../../../models/notification/transport_configs.dart';
import 'mqtt_codec.dart';
import 'notification_transport.dart';
import '../../../utils/logging_service.dart';

/// Strategy hook so tests can substitute a fake socket.
typedef MqttSocketOpener =
    Future<Socket> Function(String host, int port, bool useTls);

Future<Socket> _defaultMqttOpener(String host, int port, bool useTls) {
  if (useTls) return SecureSocket.connect(host, port);
  return Socket.connect(host, port);
}

class MqttTransport extends NotificationTransport {
  MqttTransportConfig _config;
  final Duration _timeout;
  final MqttSocketOpener _open;

  MqttTransport({
    required MqttTransportConfig config,
    Duration timeout = const Duration(seconds: 10),
    MqttSocketOpener? opener,
  }) : _config = config,
       _timeout = timeout,
       _open = opener ?? _defaultMqttOpener;

  @override
  NotificationTransportKind get kind => NotificationTransportKind.mqtt;

  @override
  String get name => 'MQTT';

  @override
  bool get isConfigured => _config.isConfigured;

  void updateConfig(MqttTransportConfig config) {
    _config = config;
  }

  MqttTransportConfig get config => _config;

  @override
  Future<NotificationResult> send(NotificationMessage message) async {
    final category = message.category;
    final title = message.title;
    final body = message.body;
    if (!isConfigured) {
      return NotificationResult.fail('MQTT not configured');
    }
    try {
      return await _runSession(category, title, body).timeout(_timeout);
    } on TimeoutException {
      return NotificationResult.fail(
        'MQTT session timed out after ${_timeout.inSeconds}s',
      );
    } catch (e) {
      Log.error(
        '[Notifications/MQTT] Send failed: $e',
        source: 'MqttTransport',
        error: e,
      );
      return NotificationResult.fail(e.toString());
    }
  }

  Future<NotificationResult> _runSession(
    NotificationCategory category,
    String title,
    String body,
  ) async {
    final socket = await _open(_config.host, _config.port, _config.useTls);
    final session = _MqttSession(socket);
    try {
      socket.add(
        MqttCodec.connect(
          clientId: _config.clientId.isEmpty ? 'skotiq' : _config.clientId,
          keepAliveSeconds: 60,
          username: _config.username,
          password: _config.password,
        ),
      );
      final connack = await session.readPacket();
      if (connack.type != MqttCodec.typeConnack) {
        throw Exception('Expected CONNACK, got ${connack.type}');
      }
      // CONNACK: byte 1 = session-present flags, byte 2 = return code.
      // 0x00 = accepted; non-zero rejects.
      if (connack.body.length != 2 ||
          (connack.body[0] & 0xfe) != 0 ||
          connack.body[1] != 0) {
        final rc = connack.body.length >= 2
            ? connack.body[1].toRadixString(16)
            : '??';
        throw Exception('MQTT broker returned invalid CONNACK (rc=0x$rc)');
      }

      final qos = (_config.qos < 0 || _config.qos > 2) ? 0 : _config.qos;
      final effectiveQos = qos == 2 ? 1 : qos;
      if (qos == 2) {
        Log.info(
          '[Notifications/MQTT] QoS 2 downgraded to QoS 1 (PUBREC/PUBREL not implemented).',
          source: 'MqttTransport',
        );
      }

      final payload = jsonEncode({
        'source': 'skotiq',
        'category': category.storageKey,
        'categoryLabel': category.label,
        'title': title,
        'body': body,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      });

      const packetId = 1;
      socket.add(
        MqttCodec.publish(
          topic: _config.topic,
          payload: utf8.encode(payload),
          qos: effectiveQos,
          retain: _config.retain,
          packetId: packetId,
        ),
      );

      if (effectiveQos == 1) {
        final puback = await session.readPacket();
        if (puback.type != MqttCodec.typePuback) {
          throw Exception('Expected PUBACK, got ${puback.type}');
        }
        if (puback.body.length != 2 ||
            puback.body[0] != 0 ||
            puback.body[1] != packetId) {
          throw Exception('MQTT broker returned PUBACK for the wrong packet');
        }
      }

      socket.add(MqttCodec.disconnect);
      await socket.flush();
      await socket.close();
      return NotificationResult.ok();
    } catch (e) {
      try {
        await socket.close();
      } catch (_) {
        /* already closed */
      }
      rethrow;
    } finally {
      session.dispose();
    }
  }
}

class _MqttSession {
  final Socket _socket;
  late StreamSubscription<List<int>> _subscription;
  final MqttFrameReader _reader = MqttFrameReader();
  final List<Completer<MqttFrame>> _waiters = [];
  final List<MqttFrame> _pendingPackets = [];
  Object? _streamError;

  _MqttSession(this._socket) {
    _subscription = _socket.listen(_onData, onError: _onError, onDone: _onDone);
  }

  void _onData(List<int> bytes) {
    try {
      _reader.add(bytes, (packet) {
        if (_waiters.isNotEmpty) {
          _waiters.removeAt(0).complete(packet);
        } else {
          // Brokers can respond between socket.add() and readPacket(). Keep
          // that response instead of dropping it and timing out a healthy
          // connection.
          _pendingPackets.add(packet);
        }
      });
    } catch (error) {
      _onError(error);
    }
  }

  void _onError(Object e) {
    _streamError = e;
    for (final w in _waiters) {
      w.completeError(e);
    }
    _waiters.clear();
  }

  void _onDone() {
    final err =
        _streamError ?? StateError('MQTT socket closed before reply arrived');
    for (final w in _waiters) {
      w.completeError(err);
    }
    _waiters.clear();
  }

  Future<MqttFrame> readPacket() {
    if (_pendingPackets.isNotEmpty) {
      return Future.value(_pendingPackets.removeAt(0));
    }
    if (_streamError != null) {
      return Future.error(_streamError!);
    }
    final completer = Completer<MqttFrame>();
    _waiters.add(completer);
    return completer.future;
  }

  void dispose() {
    _subscription.cancel();
  }
}
