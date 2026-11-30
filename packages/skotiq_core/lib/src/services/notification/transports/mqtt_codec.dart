// MQTT 3.1.1 packet encoding and framing: the subset Skotiq speaks
// (§3.1 CONNECT with optional will, §3.3 PUBLISH, §3.8 SUBSCRIBE,
// §3.12 PINGREQ, §3.14 DISCONNECT). No external client package: the
// notification transport and the Home Assistant session both use this.

import 'dart:convert';
import 'dart:typed_data';

/// The last-will message a broker publishes when the session drops.
class MqttWill {
  const MqttWill({
    required this.topic,
    required this.payload,
    this.retain = false,
  });

  final String topic;
  final String payload;
  final bool retain;
}

abstract final class MqttCodec {
  static const int typeConnack = 2;
  static const int typePublish = 3;
  static const int typePuback = 4;

  static final Uint8List disconnect = Uint8List.fromList(const [0xe0, 0x00]);
  static final Uint8List pingRequest = Uint8List.fromList(const [0xc0, 0x00]);

  /// CONNECT with a clean session.
  static Uint8List connect({
    required String clientId,
    required int keepAliveSeconds,
    String? username,
    String? password,
    MqttWill? will,
  }) {
    final hasUser = username != null && username.isNotEmpty;
    final hasPassword = password != null && password.isNotEmpty;
    var flags = 0x02;
    if (will != null) {
      flags |= 0x04;
      if (will.retain) flags |= 0x20;
    }
    if (hasUser) flags |= 0x80;
    if (hasPassword) flags |= 0x40;

    final variable = BytesBuilder()
      ..add(encodeString('MQTT'))
      ..addByte(0x04)
      ..addByte(flags)
      ..addByte((keepAliveSeconds >> 8) & 0xff)
      ..addByte(keepAliveSeconds & 0xff);

    final payload = BytesBuilder()..add(encodeString(clientId));
    if (will != null) {
      payload
        ..add(encodeString(will.topic))
        ..add(encodeString(will.payload));
    }
    if (hasUser) payload.add(encodeString(username));
    if (hasPassword) payload.add(encodeString(password));
    return frame(0x10, variable.toBytes(), payload.toBytes());
  }

  /// PUBLISH at [qos] 0 or 1; [packetId] is written only for QoS 1.
  static Uint8List publish({
    required String topic,
    required List<int> payload,
    int qos = 0,
    bool retain = false,
    int packetId = 0,
  }) {
    final variable = BytesBuilder()..add(encodeString(topic));
    if (qos > 0) {
      variable
        ..addByte((packetId >> 8) & 0xff)
        ..addByte(packetId & 0xff);
    }
    final firstByte =
        (typePublish << 4) | ((qos & 0x03) << 1) | (retain ? 1 : 0);
    return frame(firstByte, variable.toBytes(), Uint8List.fromList(payload));
  }

  /// SUBSCRIBE to one [topicFilter] at [qos].
  static Uint8List subscribe({
    required int packetId,
    required String topicFilter,
    int qos = 0,
  }) {
    final variable = BytesBuilder()
      ..addByte((packetId >> 8) & 0xff)
      ..addByte(packetId & 0xff);
    final payload = BytesBuilder()
      ..add(encodeString(topicFilter))
      ..addByte(qos & 0x03);
    return frame(0x82, variable.toBytes(), payload.toBytes());
  }

  /// A packet: [firstByte], the remaining length, then the two parts.
  static Uint8List frame(
    int firstByte,
    Uint8List variableHeader,
    Uint8List payload,
  ) {
    final out = BytesBuilder()
      ..addByte(firstByte)
      ..add(encodeRemainingLength(variableHeader.length + payload.length))
      ..add(variableHeader)
      ..add(payload);
    return out.toBytes();
  }

  /// A UTF-8 string with its two-byte length prefix.
  static Uint8List encodeString(String s) {
    final bytes = utf8.encode(s);
    if (bytes.length > 0xffff) {
      throw Exception('MQTT string too long (${bytes.length})');
    }
    final out = BytesBuilder()
      ..addByte((bytes.length >> 8) & 0xff)
      ..addByte(bytes.length & 0xff)
      ..add(bytes);
    return out.toBytes();
  }

  static Uint8List encodeRemainingLength(int length) {
    final out = BytesBuilder();
    var x = length;
    do {
      var encoded = x % 128;
      x ~/= 128;
      if (x > 0) encoded |= 0x80;
      out.addByte(encoded);
    } while (x > 0);
    return out.toBytes();
  }
}

/// One received packet.
class MqttFrame {
  const MqttFrame(this.firstByte, this.body);

  final int firstByte;
  final Uint8List body;

  int get type => (firstByte >> 4) & 0x0f;
}

/// Splits a broker's byte stream into packets.
class MqttFrameReader {
  final List<int> _buffer = [];

  /// Appends [bytes] and hands every packet now complete to [onFrame], in
  /// order. Throws [FormatException] on a remaining length longer than four
  /// bytes.
  void add(List<int> bytes, void Function(MqttFrame frame) onFrame) {
    _buffer.addAll(bytes);
    while (_buffer.length >= 2) {
      var multiplier = 1;
      var value = 0;
      var i = 1;
      var complete = false;
      while (i < _buffer.length) {
        final b = _buffer[i];
        value += (b & 0x7f) * multiplier;
        multiplier *= 128;
        i++;
        if ((b & 0x80) == 0) {
          complete = true;
          break;
        }
        if (multiplier > 128 * 128 * 128) {
          throw const FormatException('MQTT remaining length malformed');
        }
      }
      if (!complete) break;
      final totalLen = i + value;
      if (_buffer.length < totalLen) break;
      final frame = MqttFrame(
        _buffer[0],
        Uint8List.fromList(_buffer.sublist(i, totalLen)),
      );
      _buffer.removeRange(0, totalLen);
      onFrame(frame);
    }
  }

  void clear() => _buffer.clear();
}
