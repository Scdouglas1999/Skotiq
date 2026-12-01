import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../production/headless_windows_smoke.dart' as smoke;
import '../../production/src/host_client.dart';

void main() {
  test('headless windows smoke', () async {
    await _webSocketCase('pong', (socket) {
      socket.listen((_) => socket.add(jsonEncode({'type': 'pong'})));
    });
    await _webSocketCase('closed without pong', (socket) {
      unawaited(socket.close());
    }, fails: true);
    await _webSocketCase(
      'silent peer',
      (socket) {
        socket.listen((_) {});
      },
      fails: true,
      timesOut: true,
    );

    for (final partialBody in [false, true]) {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      final accepted = Completer<void>();
      server.listen((request) async {
        accepted.complete();
        if (partialBody) {
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"unfinished":');
          await request.response.flush();
        }
        // Intentionally leave either the headers or the body incomplete.
      });
      final timer = Stopwatch()..start();
      try {
        await _expectFailure(
          smoke.requestSmokeJson(
            client,
            _uri(server),
            '/stalled',
            timeout: const Duration(milliseconds: 150),
          ),
          timeout: true,
        );
        expect(
          accepted.isCompleted,
          isTrue,
          reason: 'HTTP fixture was not reached',
        );
        expect(
          timer.elapsed < const Duration(seconds: 3),
          isTrue,
          reason: 'HTTP deadline did not bound a stalled response',
        );
      } finally {
        client.close(force: true);
        await server.close(force: true);
      }
    }

    await _hostHeadersCase();
    expect(
      hostEventsUri(Uri.parse('http://10.0.0.5:7624/api')).toString() ==
          'ws://10.0.0.5:7624/events?version=$skotiqRelease',
      isTrue,
      reason:
          'event socket URI: ${hostEventsUri(Uri.parse('http://10.0.0.5:7624'))}',
    );

    final good = _fits();
    smoke.validateSmokeFits(good);
    for (final bad in [
      _fits(width: 64),
      _fits(object: 'Unrelated capture'),
      _fits(exposure: '10'),
      good.sublist(0, 3000),
    ]) {
      await _expectFailure(Future.sync(() => smoke.validateSmokeFits(bad)));
    }
    stdout.writeln(
      'Windows smoke protocol self-tests passed: '
      'pong, premature close, silent peer, host headers, event socket URI, '
      'stalled headers/body, '
      'FITS dimensions/metadata/payload. No native Windows runtime was tested.',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<void> _webSocketCase(
  String label,
  void Function(WebSocket) serve, {
  bool fails = false,
  bool timesOut = false,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  WebSocket? socket;
  server.listen((request) async {
    socket = await WebSocketTransformer.upgrade(request);
    serve(socket!);
  });
  final timer = Stopwatch()..start();
  try {
    final result = expectEventsPong(
      _uri(server),
      'test-token',
      timeout: const Duration(milliseconds: 150),
    );
    if (fails) {
      await _expectFailure(result, timeout: timesOut);
    } else {
      await result;
    }
    expect(socket != null, isTrue, reason: '$label fixture was not reached');
    expect(
      timer.elapsed < const Duration(seconds: 3),
      isTrue,
      reason: '$label exceeded its bounded wait',
    );
  } finally {
    await socket?.close().timeout(const Duration(seconds: 1));
    await server.close(force: true);
  }
}

/// What a host sees of a request the smoke tools make.
Future<void> _hostHeadersCase() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <String, String?>{};
  server.listen((request) async {
    for (final name in ['x-skotiq-version', 'content-type', 'authorization']) {
      seen[name] = request.headers.value(name);
    }
    await request.response.close();
  });
  final client = HttpClient();
  try {
    for (final token in ['test-token', null]) {
      seen.clear();
      final request = await client.openUrl('GET', _uri(server));
      setHostHeaders(request, token: token);
      await (await request.close()).drain<void>();
      expect(
        seen['x-skotiq-version'] == skotiqRelease &&
            seen['content-type'] == 'application/json; charset=utf-8' &&
            seen['authorization'] == (token == null ? null : 'Bearer $token'),
        isTrue,
        reason: 'host headers: $seen',
      );
    }
  } finally {
    client.close(force: true);
    await server.close(force: true);
  }
}

Uri _uri(HttpServer server) => Uri.parse('http://127.0.0.1:${server.port}');

Future<void> _expectFailure(
  Future<Object?> action, {
  bool timeout = false,
}) async {
  Object? failure;
  try {
    await action;
  } catch (error) {
    failure = error;
  }
  expect(
    failure != null,
    isTrue,
    reason: 'Expected failure, but the smoke check passed',
  );
  if (timeout) {
    expect(
      failure is TimeoutException,
      isTrue,
      reason: 'Expected timeout: $failure',
    );
  }
}

List<int> _fits({
  int width = 128,
  String object = 'Windows smoke simulator',
  String exposure = '0.01',
}) {
  final cards = {
    'SIMPLE': 'T',
    'BITPIX': '16',
    'NAXIS': '2',
    'NAXIS1': '$width',
    'NAXIS2': '96',
    'OBJECT': "'$object'",
    'EXPTIME': exposure,
    'DATE-OBS': "'2026-11-14T12:00:00.000Z'",
  };
  final header = StringBuffer();
  for (final card in cards.entries) {
    header.write('${card.key.padRight(8)}= ${card.value}'.padRight(80));
  }
  header.write('END'.padRight(80));
  return [
    ...ascii.encode(header.toString().padRight(2880)),
    ...List<int>.filled(128 * 96 * 2, 0),
  ];
}
