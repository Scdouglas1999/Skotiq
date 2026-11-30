// LAN alert broadcaster: the host side of the datagram in
// lan_push_frame.dart. It sends on 255.255.255.255 and on a private
// multicast group from every active interface, so a phone whose socket to
// the host dropped still receives critical alerts on the same LAN.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../ports.dart';
import 'lan_push_frame.dart';

final _lanPushBroadcasterLog = Logger('skotiq.LanPushBroadcaster');

/// Severity floor that controls which frames the broadcaster forwards.
/// Defaults to [LanPushSeverityFilter.critical] so the UDP fan-out
/// carries only the events that need to wake a sleeping client. Set to
/// [LanPushSeverityFilter.warning] to also forward `warning`-class
/// pushes; `LanPushSeverityFilter.info` is intended for tests.
enum LanPushSeverityFilter { info, warning, critical }

extension _SeverityFilterMatch on LanPushSeverityFilter {
  bool admits(int severityCode) {
    switch (this) {
      case LanPushSeverityFilter.info:
        return true;
      case LanPushSeverityFilter.warning:
        return severityCode >= kLanPushSeverityWarning;
      case LanPushSeverityFilter.critical:
        return severityCode >= kLanPushSeverityCritical;
    }
  }
}

/// Sink used by [LanPushBroadcaster] to send datagrams. Production binds
/// real `RawDatagramSocket`s; tests inject a recording sink so they can
/// assert the encoded bytes without going through the network stack.
abstract class LanPushDatagramSink {
  /// Send [bytes] to [address] on [port]. Implementations should not
  /// throw on transient errors (e.g. interface flap) — log and continue.
  void send(List<int> bytes, InternetAddress address, int port);

  /// Close any underlying socket handles. Idempotent.
  Future<void> close();
}

/// LAN UDP broadcaster for critical push notifications.
///
/// Lifecycle:
///   1. Construct with the server's fingerprint and the per-interface
///      port (default 45681).
///   2. Call [start] once — binds a UDP socket per active interface and
///      joins the multicast group on each.
///   3. Call [sendCriticalPush] for every critical-severity push that
///      should reach off-WS clients. The broadcaster filters by
///      [severityFilter] (default: critical only).
///   4. Call [stop] on shutdown.
///
/// Failure modes are surfaced via a logger rather than rethrown:
/// failing to bind one interface (e.g. transient sleep/wake) should
/// not bring the server down. Total failure (no interface bound) is
/// still represented — the broadcaster is marked inactive and every
/// subsequent [sendCriticalPush] logs a warning.
class LanPushBroadcaster {
  /// UDP port the broadcaster targets.
  final int port;

  /// SHA-256 server fingerprint. Used both to derive the HMAC key and to
  /// stamp each outgoing frame's `serverFingerprint` field.
  final String serverFingerprint;

  /// Severity floor. Frames at or above this severity get broadcast.
  final LanPushSeverityFilter severityFilter;

  /// Custom sink for tests. When null, real `RawDatagramSocket`s are
  /// bound on every active interface during [start].
  final LanPushDatagramSink? overrideSink;

  /// Logger sink. Production wires this to `LoggingService` via a
  /// closure; tests inject a recording closure.
  final void Function(
    LanPushLogLevel level,
    String message, {
    Map<String, Object?>? fields,
  })?
  logger;

  late final List<int> _hmacKey = derivePushHmacKey(serverFingerprint);

  // One sink per bound interface. Each sink hides the socket detail so
  // tests can swap them out wholesale.
  final List<LanPushDatagramSink> _sinks = [];

  // Real socket handles — kept separately so close() can call them
  // directly. Empty when [overrideSink] is supplied.
  final List<RawDatagramSocket> _sockets = [];

  bool _started = false;
  bool _active = false;

  LanPushBroadcaster({
    required this.serverFingerprint,
    this.port = kLanPushDefaultPort,
    this.severityFilter = LanPushSeverityFilter.critical,
    this.overrideSink,
    this.logger,
  });

  /// True between a successful [start] and a [stop]. Stays false if
  /// no interface bound during start, so callers can detect a total
  /// fan-out failure via this flag instead of by guessing from logs.
  bool get isActive => _active;

  /// True after [start] has been called at least once. Used to make the
  /// method idempotent.
  bool get isStarted => _started;

  /// Number of currently-active sinks (interfaces). Tests use this to
  /// assert the bind succeeded.
  int get activeSinkCount => _sinks.length;

  Future<void> start() async {
    if (_started) return;
    _started = true;

    final overrideSinkLocal = overrideSink;
    if (overrideSinkLocal != null) {
      _sinks.add(overrideSinkLocal);
      _active = true;
      _log(
        LanPushLogLevel.info,
        'LAN push broadcaster started (override sink)',
        fields: {'port': port},
      );
      return;
    }

    final interfaces = await _listInterfaces();
    if (interfaces.isEmpty) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: no IPv4 interfaces available; '
        'broadcaster will not fan out to LAN',
        fields: {'port': port},
      );
      return;
    }

    final multicastTarget = InternetAddress(kLanPushMulticastAddress);
    for (final interface in interfaces) {
      final ipv4 = interface.addresses
          .where((a) => a.type == InternetAddressType.IPv4)
          .toList();
      if (ipv4.isEmpty) continue;
      try {
        final socket = await RawDatagramSocket.bind(
          ipv4.first,
          0,
          reuseAddress: true,
        );
        socket.broadcastEnabled = true;
        try {
          socket.joinMulticast(multicastTarget, interface);
        } catch (e) {
          // Joining a multicast group can fail on interfaces that don't
          // support multicast (some virtual adapters). The unicast
          // broadcast path still works on the same socket, so log and
          // keep the socket open.
          _log(
            LanPushLogLevel.warning,
            'LAN push broadcaster: multicast join failed; continuing '
            'with broadcast-only fan-out on this interface',
            fields: {'interface': interface.name, 'error': '$e'},
          );
        }
        _sockets.add(socket);
        _sinks.add(_RawSocketSink(socket));
      } catch (e) {
        _log(
          LanPushLogLevel.warning,
          'LAN push broadcaster: bind failed on interface',
          fields: {
            'interface': interface.name,
            'address': ipv4.first.address,
            'error': '$e',
          },
        );
      }
    }

    _active = _sinks.isNotEmpty;
    if (_active) {
      _log(
        LanPushLogLevel.info,
        'LAN push broadcaster started',
        fields: {'port': port, 'interfaces': _sinks.length},
      );
    } else {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: no interfaces bound; will not fan out',
        fields: {'port': port},
      );
    }
  }

  Future<List<NetworkInterface>> _listInterfaces() async {
    try {
      return await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
    } catch (e) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: failed to enumerate interfaces',
        fields: {'error': '$e'},
      );
      return const <NetworkInterface>[];
    }
  }

  /// Fan out [frame] to broadcast + multicast addresses on every bound
  /// interface. The frame's [PushNotificationFrame.serverFingerprint] is
  /// overwritten with the broadcaster's fingerprint so a caller passing a
  /// stale or wrong value still emits a verifiable frame.
  Future<void> sendCriticalPush(PushNotificationFrame frame) async {
    if (!_started) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: sendCriticalPush before start() — dropping',
        fields: {'id': frame.id},
      );
      return;
    }
    final stamped = PushNotificationFrame(
      id: frame.id,
      severity: frame.severity,
      title: frame.title,
      body: frame.body,
      data: frame.data,
      timestamp: frame.timestamp,
      serverFingerprint: serverFingerprint,
    );
    if (!severityFilter.admits(stamped.severityCode)) {
      return;
    }
    if (_sinks.isEmpty) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: no sinks; cannot forward push',
        fields: {'id': stamped.id, 'severity': stamped.severity},
      );
      return;
    }
    final Uint8List bytes;
    try {
      bytes = encodePushFrame(stamped, hmacKey: _hmacKey);
    } catch (e) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: encode failed — dropping frame',
        fields: {'id': stamped.id, 'error': '$e'},
      );
      return;
    }

    final broadcastAddr = InternetAddress(kLanPushBroadcastAddress);
    final multicastAddr = InternetAddress(kLanPushMulticastAddress);
    for (final sink in _sinks) {
      _safeSend(sink, bytes, broadcastAddr);
      _safeSend(sink, bytes, multicastAddr);
    }
  }

  /// Send through [sink], swallowing transport-layer failures so one bad
  /// interface doesn't abort the fan-out to the others. The default
  /// `_RawSocketSink` already catches `socket.send` errors internally;
  /// this is a belt-and-braces guard for custom sinks (tests, future
  /// overrides) so a sink that throws from its `send` doesn't take down
  /// the broadcaster.
  void _safeSend(
    LanPushDatagramSink sink,
    Uint8List bytes,
    InternetAddress address,
  ) {
    try {
      sink.send(bytes, address, port);
    } catch (e) {
      _log(
        LanPushLogLevel.warning,
        'LAN push broadcaster: sink send failed',
        fields: {'address': address.address, 'error': '$e'},
      );
    }
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _active = false;
    for (final sink in _sinks) {
      try {
        await sink.close();
      } catch (e) {
        _log(
          LanPushLogLevel.warning,
          'LAN push broadcaster: error closing sink',
          fields: {'error': '$e'},
        );
      }
    }
    _sinks.clear();
    _sockets.clear();
  }

  void _log(
    LanPushLogLevel level,
    String message, {
    Map<String, Object?>? fields,
  }) {
    final l = logger;
    if (l != null) {
      l(level, message, fields: fields);
      return;
    }
    _lanPushBroadcasterLog.log(switch (level) {
      LanPushLogLevel.info => Level.INFO,
      LanPushLogLevel.warning => Level.WARNING,
      LanPushLogLevel.error => Level.SEVERE,
    }, message + (fields == null ? '' : ' fields=$fields'));
  }
}

class _RawSocketSink implements LanPushDatagramSink {
  final RawDatagramSocket socket;

  _RawSocketSink(this.socket);

  @override
  void send(List<int> bytes, InternetAddress address, int port) {
    try {
      socket.send(bytes, address, port);
    } catch (e) {
      // Per-send transport errors (interface lost, no route to host) are
      // expected across sleep/wake. The host logger is not reachable here;
      // a socket that always fails surfaces as a missing notification on
      // the client. Nothing rethrows — losing one frame on one socket must
      // not abort the fan-out to the remaining sinks.
      _lanPushBroadcasterLog.warning('LanPush datagram send failed: $e');
    }
  }

  @override
  Future<void> close() async {
    try {
      socket.close();
    } catch (_) {
      // RawDatagramSocket.close() is documented as idempotent and never
      // throws on normal shutdown; if it does we cannot meaningfully
      // recover.
    }
  }
}
