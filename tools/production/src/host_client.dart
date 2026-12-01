import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:skotiq_remote_protocol/wire.dart';

export 'package:skotiq_remote_protocol/wire.dart' show skotiqRelease;

/// Names this release on [request], marks the body as JSON and, with a
/// [token], presents it as the bearer.
void setHostHeaders(HttpClientRequest request, {String? token}) {
  request.headers.set(LinkVersion.header, skotiqRelease);
  request.headers.contentType = ContentType.json;
  if (token != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
}

/// The host's event socket on the host at [baseUri]. The socket presents its
/// token as the bearer header.
Uri hostEventsUri(Uri baseUri) => Uri(
  scheme: 'ws',
  host: baseUri.host,
  port: baseUri.port,
  path: '/events',
  queryParameters: {LinkVersion.queryParameter: skotiqRelease},
);

/// Opens the event socket, sends a ping and waits for the pong. Fails when
/// the socket closes first, and times out after [timeout] at each step.
Future<void> expectEventsPong(
  Uri baseUri,
  String token, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final socket = await WebSocket.connect(
    hostEventsUri(baseUri).toString(),
    headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
  ).timeout(timeout);
  try {
    socket.add(jsonEncode({'type': 'ping'}));
    await socket
        .firstWhere((message) {
          final data = jsonDecode(message as String) as Map<String, dynamic>;
          return data['type'] == 'pong';
        })
        .timeout(timeout);
  } finally {
    await socket.close().timeout(timeout);
  }
}
