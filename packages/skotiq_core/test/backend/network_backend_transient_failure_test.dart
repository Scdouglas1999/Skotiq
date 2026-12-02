// A read the host link dropped is tried again by the kind of failure, not by
// the words in it: a package:http transport failure is transient whatever it
// says, and a failure of another type is not, whatever it says.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:skotiq_core/src/backend/network_backend.dart';

/// Fails the first request with [first], then answers every request with an
/// empty device list.
class _FailOnceClient extends http.BaseClient {
  _FailOnceClient(this.first);

  final Object first;
  int requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    if (requests == 1) throw first;
    return http.StreamedResponse(
      Stream.value('[]'.codeUnits),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
}

void main() {
  Future<_FailOnceClient> read(Object first, {bool disposed = false}) async {
    final client = _FailOnceClient(first);
    final backend = NetworkBackend(
      serverHost: '127.0.0.1',
      serverPort: 9999,
      webSocketPort: 9999,
      httpClient: client,
      autoConnectWebSocket: false,
    );
    if (disposed) {
      backend.dispose();
    } else {
      addTearDown(backend.dispose);
    }
    try {
      await backend.getConnectedDevices();
    } on Object {
      // The answer under test is how many requests were made.
    }
    return client;
  }

  test('a transport failure that names no known word is retried', () async {
    final client = await read(http.ClientException('Bad response from host'));
    expect(client.requests, 2);
  });

  test('a failure of another type is not retried for its words', () async {
    final client = await read(const FormatException('network timeout'));
    expect(client.requests, 1);
  });

  test(
    'a TLS failure is not retried: the handshake answers the same',
    () async {
      final client = await read(
        const HandshakeException('Connection terminated during handshake'),
      );
      expect(client.requests, 1);
    },
  );

  test('a disposed backend does not retry its closed client', () async {
    final client = await read(
      http.ClientException('HTTP request failed. Client is already closed.'),
      disposed: true,
    );
    expect(client.requests, 1);
  });
}
