import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/services.dart';

void main() {
  test('parses hostnames and custom ports', () {
    final endpoint = RigAddress.parse('rig.example.ts.net:8123');

    expect(endpoint.host, 'rig.example.ts.net');
    expect(endpoint.port, 8123);
    expect(endpoint.scheme, 'http');
  });

  test('keeps an unbracketed IPv6 literal intact at the default port', () {
    final endpoint = RigAddress.parse('fd7a:115c:a1e0::1');

    expect(endpoint.host, 'fd7a:115c:a1e0::1');
    expect(endpoint.port, 8080);
    expect(endpoint.authority, '[fd7a:115c:a1e0::1]:8080');
  });

  test('parses a bracketed IPv6 literal with a custom port', () {
    final endpoint = RigAddress.parse('[2001:db8::5]:8443');

    expect(endpoint.host, '2001:db8::5');
    expect(endpoint.port, 8443);
  });

  test('accepts a pasted HTTPS server URL', () {
    final endpoint = RigAddress.parse('https://rig.local:9443/');

    expect(endpoint.host, 'rig.local');
    expect(endpoint.port, 9443);
    expect(endpoint.scheme, 'https');
  });

  test('rejects malformed and out-of-range ports', () {
    expect(
      () => RigAddress.parse('rig.local:not-a-port'),
      throwsFormatException,
    );
    expect(() => RigAddress.parse('rig.local:70000'), throwsFormatException);
  });
}
