import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/models/notification/notification_categories.dart';
import 'package:skotiq_core/src/models/notification/transport_configs.dart';
import 'package:skotiq_core/src/services/home_assistant/ha_mqtt_session_client.dart';
import 'package:skotiq_core/src/services/notification/transports/mqtt_transport.dart';
import 'package:skotiq_core/src/services/notification/transports/notification_transport.dart';

/// A loopback broker that accepts one client, answers CONNECT with an
/// accepted CONNACK (and a QoS 1 PUBLISH with PUBACK id 1), and records every
/// byte the client sends.
class _Broker {
  _Broker._(this.server);

  final ServerSocket server;
  final received = <int>[];
  final _closed = Completer<void>();

  static Future<_Broker> start({bool pubAck = false}) async {
    final broker = _Broker._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    broker.server.listen((socket) {
      var answered = false;
      socket.listen(
        (bytes) {
          broker.received.addAll(bytes);
          if (!answered) {
            answered = true;
            socket.add([0x20, 0x02, 0x00, 0x00]);
            if (pubAck) socket.add([0x40, 0x02, 0x00, 0x01]);
          }
        },
        onDone: () {
          if (!broker._closed.isCompleted) broker._closed.complete();
          socket.destroy();
        },
      );
    });
    return broker;
  }

  Future<void> clientClosed() =>
      _closed.future.timeout(const Duration(seconds: 2));

  Future<void> close() => server.close();
}

List<int> _str(String s) {
  final b = utf8.encode(s);
  return [b.length >> 8, b.length & 0xff, ...b];
}

List<int> _packet(int first, List<int> body) {
  assert(body.length < 128);
  return [first, body.length, ...body];
}

void main() {
  test('notification transport: CONNECT, QoS 1 PUBLISH, DISCONNECT', () async {
    final broker = await _Broker.start(pubAck: true);
    addTearDown(broker.close);
    final transport = MqttTransport(
      config: MqttTransportConfig(
        host: InternetAddress.loopbackIPv4.address,
        port: broker.server.port,
        topic: 'sk/t',
        username: 'u',
        password: 'p',
        qos: 1,
        retain: true,
        clientId: 'rig',
      ),
      timeout: const Duration(seconds: 2),
    );

    final result = await transport.send(
      NotificationMessage(
        category: NotificationCategory.custom,
        title: 'T',
        body: 'B',
      ),
    );
    expect(result.success, isTrue);
    await broker.clientClosed();

    final connect = _packet(0x10, [
      ..._str('MQTT'),
      0x04,
      0xc2,
      0x00,
      0x3c,
      ..._str('rig'),
      ..._str('u'),
      ..._str('p'),
    ]);
    final bytes = broker.received;
    expect(bytes.sublist(0, connect.length), connect);
    final publish = bytes.sublist(connect.length);
    // QoS 1, retain: 0x33. Topic, then packet id 1, then the JSON body.
    expect(publish[0], 0x33);
    var at = 1;
    while (publish[at] & 0x80 != 0) {
      at++;
    }
    at++;
    expect(publish.sublist(at, at + 6), _str('sk/t'));
    expect(publish.sublist(at + 6, at + 8), [0x00, 0x01]);
    expect(bytes.sublist(bytes.length - 2), [0xe0, 0x00]);
    final json = utf8.decode(publish.sublist(at + 8, publish.length - 2));
    expect(jsonDecode(json), containsPair('title', 'T'));
  });

  test(
    'Home Assistant session: CONNECT with will, PUBLISH, SUBSCRIBE',
    () async {
      final broker = await _Broker.start();
      addTearDown(broker.close);
      final client = HaMqttSessionClient(
        broker: MqttTransportConfig(
          host: InternetAddress.loopbackIPv4.address,
          port: broker.server.port,
          username: 'u',
          password: 'p',
        ),
        clientId: 'ha',
        willTopic: 'sk/avail',
      );
      await client.connect();
      client.publish('sk/s', 'on', retain: true);
      client.subscribe('sk/cmd/#');
      await client.disconnect();
      await broker.clientClosed();

      expect(broker.received, [
        ..._packet(0x10, [
          ..._str('MQTT'),
          0x04,
          0xe6,
          0x00,
          0x3c,
          ..._str('ha'),
          ..._str('sk/avail'),
          ..._str('offline'),
          ..._str('u'),
          ..._str('p'),
        ]),
        ..._packet(0x31, [..._str('sk/s'), ...utf8.encode('on')]),
        ..._packet(0x82, [0x00, 0x01, ..._str('sk/cmd/#'), 0x00]),
        0xe0,
        0x00,
      ]);
    },
  );

  test('empty client ids fall back per client', () async {
    final broker = await _Broker.start();
    addTearDown(broker.close);
    final client = HaMqttSessionClient(
      broker: MqttTransportConfig(
        host: InternetAddress.loopbackIPv4.address,
        port: broker.server.port,
      ),
      clientId: '',
      willTopic: 'w',
    );
    await client.connect();
    await client.disconnect();
    await broker.clientClosed();
    expect(broker.received.sublist(12, 12 + 11), _str('skotiq_ha'));
  });
}
