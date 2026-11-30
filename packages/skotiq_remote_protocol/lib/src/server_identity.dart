import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

import 'wire/wire_enum.dart';

final _serverIdentityLog = Logger('skotiq.ServerIdentity');

/// Stable SHA-256 fingerprint for a Skotiq remote-control host.
///
/// Derived from server-held secret material (typically the persistent admin
/// token or a dedicated identity key). Operators compare the short form shown
/// in QR confirmation UI against the value on the desktop remote-access screen.
String computeServerFingerprint(String serverSecret) {
  final normalized = serverSecret.trim();
  if (normalized.isEmpty) {
    throw ArgumentError.value(
      serverSecret,
      'serverSecret',
      'must not be empty',
    );
  }
  final digest = sha256.convert(utf8.encode('skotiq-remote-v1:$normalized'));
  return digest.toString();
}

/// First [length] hex characters of [fingerprint] for compact UI display.
String shortServerFingerprint(String fingerprint, {int length = 16}) {
  if (fingerprint.length <= length) {
    return fingerprint;
  }
  return fingerprint.substring(0, length);
}

/// Which kind of Skotiq process serves the remote API.
///
/// `gui` is the desktop app with its window (the usual imaging computer);
/// `headless` is the daemon (`--headless`, a Pi appliance, a service).
enum SkotiqHostMode {
  gui('gui'),
  headless('headless');

  const SkotiqHostMode(this.wire);
  final String wire;

  /// The mode [raw] names, or null for none or a word this build does not
  /// know (a host of a later release may name another).
  static SkotiqHostMode? fromWire(String? raw) =>
      enumFromWire(values, raw, word: (mode) => mode.wire);
}

/// The computer name a host advertises in discovery and `/api/info`, as a
/// person would recognize it: `DESKTOP-OBS01`, `observatory-pi`. A trailing
/// `.local` (macOS) or domain suffix is dropped. Falls back to `Skotiq` when
/// the OS reports nothing.
String hostComputerName([String? raw]) {
  var name = (raw ?? _localHostname()).trim();
  final dot = name.indexOf('.');
  if (dot > 0) name = name.substring(0, dot);
  return name.isEmpty ? 'Skotiq' : name;
}

String _localHostname() {
  try {
    return Platform.localHostname;
  } catch (e) {
    _serverIdentityLog.warning('reading the local hostname failed: $e');
    return '';
  }
}
