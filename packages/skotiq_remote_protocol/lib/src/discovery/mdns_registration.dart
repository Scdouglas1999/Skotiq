import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:nsd/nsd.dart';

final _mdnsRegistrationLog = Logger('skotiq.MdnsRegistration');
final _mdnsServiceRegistrationLog = Logger('skotiq.MdnsServiceRegistration');

/// The `_skotiq._tcp` mDNS / DNS-SD advertisement of a host, alongside the UDP
/// beacon in `discovery.dart`: many Wi-Fi access points drop client-to-client
/// broadcast, and a VPN segment has no broadcast domain.
///
/// The TXT record is `HostAdvert.toTxt()`; it is the only TXT set any host
/// advertises. On Linux it goes through avahi-daemon with
/// `avahi-publish-service` (package avahi-utils), elsewhere through the
/// system responder with the `nsd` plugin, which has no Linux implementation.
///
/// [start] never throws: when the responder or its tool is missing it warns
/// and the host stays reachable by the UDP beacon and by address.
class MdnsServiceRegistration {
  static const String _serviceType = '_skotiq._tcp';

  /// Human-readable service name shown in OS-level pickers.
  final String name;

  /// TCP port the HTTP / WebSocket server is bound to.
  final int port;

  /// TXT records. Keys must be printable ASCII without `=` (RFC 6763 6.4);
  /// values are UTF-8.
  final Map<String, String> txt;

  /// Receives a one-line message when the advertisement cannot start.
  final void Function(String message)? onWarning;

  Registration? _registration;
  bool _started = false;

  MdnsServiceRegistration({
    required this.name,
    required this.port,
    required this.txt,
    this.onWarning,
  });

  /// `true` after [start] successfully registered the service. Stays false
  /// when registration was skipped because of a platform / permissions error.
  bool get isRegistered => _registration != null || _avahiPublisher != null;

  /// `avahi-publish-service` child on Linux, where `nsd` has no
  /// implementation. Held so [stop] can end it.
  Process? _avahiPublisher;

  /// Registers the service with the local responder; a repeated call does
  /// nothing.
  Future<void> start() async {
    if (_started) return;
    _started = true;

    final encodedTxt = <String, Uint8List?>{};
    for (final entry in txt.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      if (key.contains('=') || _hasNonPrintableAscii(key)) {
        _emitWarning(
          'mDNS: dropping invalid TXT key "${entry.key}" (must be printable ASCII, no `=`)',
        );
        continue;
      }
      encodedTxt[key] = Uint8List.fromList(utf8.encode(entry.value));
    }

    if (Platform.isLinux) {
      await _startAvahi();
      return;
    }

    final service = Service(
      name: name,
      type: _serviceType,
      port: port,
      txt: encodedTxt.isEmpty ? null : encodedTxt,
    );

    try {
      _registration = await register(service);
      _mdnsServiceRegistrationLog.info(
        'Registered mDNS service "$name" on port $port',
      );
    } on NsdError catch (e, stackTrace) {
      _emitWarning(
        'mDNS registration failed (${e.cause.name}): ${e.message} — '
        'falling back to UDP broadcast / manual entry. mDNS will be retried '
        'on next server restart.',
      );
      _mdnsServiceRegistrationLog.severe(
        'NsdError during register: $e\n$stackTrace',
      );
      _registration = null;
    } catch (e, stackTrace) {
      _emitWarning(
        'mDNS registration failed with unexpected error: $e — '
        'falling back to UDP broadcast / manual entry.',
      );
      _mdnsServiceRegistrationLog.severe(
        'Unexpected exception during register: $e\n$stackTrace',
      );
      _registration = null;
    }
  }

  /// Unregister the service. Safe to call even when [start] failed or was
  /// never called.
  Future<void> stop() async {
    final publisher = _avahiPublisher;
    _avahiPublisher = null;
    if (publisher != null) {
      // Closing stdin ends the wrapper shell, which ends the publisher.
      try {
        await publisher.stdin.close();
      } catch (e) {
        // The publisher may already have exited; kill() below still runs.
        _mdnsRegistrationLog.fine(
          'closing the avahi publisher stdin failed: $e',
        );
      }
      // The shell runs its own `kill` once `cat` sees the close; a SIGTERM
      // before that ends the shell and leaves the publisher advertising.
      await publisher.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          publisher.kill();
          return -1;
        },
      );
      _started = false;
      return;
    }
    final reg = _registration;
    _registration = null;
    if (reg == null) {
      _started = false;
      return;
    }
    try {
      await unregister(reg);
      _mdnsServiceRegistrationLog.info('Unregistered mDNS service');
    } on NsdError catch (e, stackTrace) {
      _mdnsServiceRegistrationLog.severe(
        'NsdError during unregister: $e\n$stackTrace',
      );
    } catch (e, stackTrace) {
      _mdnsServiceRegistrationLog.severe(
        'Unexpected exception during unregister: $e\n$stackTrace',
      );
    } finally {
      _started = false;
    }
  }

  /// Linux: advertise through avahi-daemon with `avahi-publish-service`.
  ///
  /// The publisher runs under a shell that exits when its stdin closes, which
  /// happens when this process exits for any reason, so a crashed host never
  /// leaves an orphan advertising an address nobody answers on. A signal to
  /// the shell ends the publisher the same way.
  Future<void> _startAvahi() async {
    final args = <String>[
      name,
      _serviceType,
      '$port',
      for (final entry in txt.entries)
        if (entry.key.isNotEmpty &&
            !entry.key.contains('=') &&
            !_hasNonPrintableAscii(entry.key))
          '${entry.key}=${entry.value}',
    ];
    final quoted = args.map(_shellQuote).join(' ');
    try {
      final process = await Process.start('/bin/sh', [
        '-c',
        'command -v avahi-publish-service >/dev/null 2>&1 || exit 127; '
            'avahi-publish-service $quoted >/dev/null 2>&1 & child=\$!; '
            // A signal to the shell ends the publisher too.
            'trap \'kill \$child 2>/dev/null; exit 0\' TERM HUP INT; '
            'cat >/dev/null; kill \$child 2>/dev/null',
      ]);
      // Give a missing tool or a dead daemon a moment to show itself.
      final early = await process.exitCode.timeout(
        const Duration(milliseconds: 400),
        onTimeout: () => -1,
      );
      if (early != -1) {
        _emitWarning(
          early == 127
              ? 'mDNS: avahi-publish-service (package avahi-utils) is not '
                    'installed, so this host is advertised by UDP broadcast '
                    'only.'
              : 'mDNS: avahi-publish-service exited ($early); this host is '
                    'advertised by UDP broadcast only.',
        );
        return;
      }
      _avahiPublisher = process;
      _mdnsServiceRegistrationLog.info(
        'Advertising "$name" on port $port through avahi',
      );
    } catch (e) {
      _emitWarning('mDNS: could not start avahi-publish-service: $e');
    }
  }

  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  void _emitWarning(String message) {
    final sink = onWarning;
    if (sink != null) {
      sink(message);
    } else {
      _mdnsServiceRegistrationLog.warning(message);
    }
  }

  static bool _hasNonPrintableAscii(String value) {
    for (final code in value.codeUnits) {
      if (code < 0x20 || code > 0x7E) return true;
    }
    return false;
  }
}
