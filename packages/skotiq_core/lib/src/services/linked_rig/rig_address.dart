import 'dart:io';

import 'package:skotiq_remote_protocol/client.dart';
import 'package:skotiq_remote_protocol/wire.dart' show kDefaultHeadlessPort;

/// An imaging computer's address as a person typed it.
class RigAddress {
  const RigAddress({
    required this.host,
    required this.port,
    required this.scheme,
    this.schemeTyped = false,
    this.portTyped = false,
  });

  final String host;
  final int port;

  /// `http` or `https`; `http` when none was typed.
  final String scheme;

  /// The address was typed as an `http://` or `https://` URL.
  final bool schemeTyped;

  /// The address carried its own port.
  final bool portTyped;

  String get authority => Uri(scheme: scheme, host: host, port: port).authority;

  /// Parses a typed address.
  ///
  /// Host names and IPv4 addresses may use `host:port`. IPv6 literals use
  /// their bare form for [defaultPort], or `[address]:port` for another
  /// port. A pasted `http://` or `https://` URL is accepted too, because the
  /// host's Remote access panel shows its address as one. Throws a
  /// [FormatException] that says what is wrong.
  static RigAddress parse(
    String input, {
    int defaultPort = kDefaultHeadlessPort,
  }) {
    final value = input.trim();
    if (value.isEmpty) {
      throw const FormatException('Please enter a server address');
    }

    if (value.startsWith('http://') || value.startsWith('https://')) {
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          (uri.path.isNotEmpty && uri.path != '/') ||
          uri.hasQuery ||
          uri.hasFragment) {
        throw const FormatException(
          'Enter a server URL without a path, query, or sign-in details',
        );
      }
      final port = uri.hasPort ? uri.port : defaultPort;
      _validatePort(port);
      return RigAddress(
        host: uri.host,
        port: port,
        scheme: uri.scheme,
        schemeTyped: true,
        portTyped: uri.hasPort,
      );
    }

    if (value.contains(RegExp(r'\s|/'))) {
      throw const FormatException('Enter a valid host name or IP address');
    }

    if (value.startsWith('[')) {
      final closingBracket = value.indexOf(']');
      if (closingBracket <= 1) {
        throw const FormatException('Enter a valid bracketed IPv6 address');
      }
      final host = value.substring(1, closingBracket);
      _validateIpv6(host);
      final remainder = value.substring(closingBracket + 1);
      if (remainder.isEmpty) {
        return RigAddress(host: host, port: defaultPort, scheme: 'http');
      }
      return RigAddress(
        host: host,
        port: _parsePortSuffix(remainder),
        scheme: 'http',
        portTyped: true,
      );
    }

    final colonCount = ':'.allMatches(value).length;
    if (colonCount > 1) {
      _validateIpv6(value);
      return RigAddress(host: value, port: defaultPort, scheme: 'http');
    }

    if (colonCount == 1) {
      final separator = value.indexOf(':');
      final host = value.substring(0, separator);
      if (host.isEmpty) {
        throw const FormatException('Enter a valid host name or IP address');
      }
      return RigAddress(
        host: host,
        port: _parsePortSuffix(value.substring(separator)),
        scheme: 'http',
        portTyped: true,
      );
    }

    return RigAddress(host: value, port: defaultPort, scheme: 'http');
  }
}

/// Asks the host at a typed address who it is, starting from [seed]. An
/// address typed without a scheme is asked over http and then over https,
/// because a TLS-only host answers plain http with a 400; an address typed
/// as a URL is asked over its own scheme only.
Future<ServerRead> readTypedAddress(
  DiscoveredServer seed, {
  required bool schemeTyped,
  required Future<ServerRead> Function(DiscoveredServer server) read,
}) async {
  final first = await read(seed);
  if (schemeTyped || first.answered) return first;
  final secure = await read(seed.copyWith(scheme: 'https'));
  return secure.answered ? secure : first;
}

int _parsePortSuffix(String suffix) {
  if (!suffix.startsWith(':') || suffix.length == 1) {
    throw const FormatException('Enter a port between 1 and 65535');
  }
  final port = int.tryParse(suffix.substring(1));
  if (port == null) {
    throw const FormatException('Enter a numeric port between 1 and 65535');
  }
  _validatePort(port);
  return port;
}

void _validatePort(int port) {
  if (port < 1 || port > 65535) {
    throw const FormatException('Enter a port between 1 and 65535');
  }
}

void _validateIpv6(String host) {
  final parsed = InternetAddress.tryParse(host);
  if (parsed == null || parsed.type != InternetAddressType.IPv6) {
    throw const FormatException('Enter a valid IPv6 address');
  }
}
