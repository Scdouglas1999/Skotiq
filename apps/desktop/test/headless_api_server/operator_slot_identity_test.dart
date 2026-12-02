import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_desktop/headless_api/auth/pairing_service.dart';
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/host.dart';
import 'package:skotiq_remote_protocol/wire.dart' show ApiScope;

import '../headless_api/handler_test_helpers.dart';
import 'package:skotiq_core/models.dart' show AppVersionInfo;

const _release = '2.5.0';

/// The operator slot names a client by the identity the auth middleware let
/// it in with.
void main() {
  late ProviderContainer container;
  late HeadlessApiServer server;
  late PairingService pairing;
  late HttpClient client;

  Future<void> startServer({required bool open}) async {
    pairing = PairingService(
      database: PairingDatabase.forTesting(NativeDatabase.memory()),
    );
    container = createHeadlessTestContainer(
      overrides: [
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: _release, buildNumber: 1),
        ),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: container,
      pairingService: pairing,
      authToken: open ? null : 'token-a',
      scopedAuthTokens: open ? const {} : const {'token-b': ApiScope.control},
      allowUnauthenticated: open,
    );
    await server.start();
    client = HttpClient();
  }

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    await pairing.close();
    container.dispose();
  });

  Future<(int, Map<String, dynamic>)> call(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.actualPort}$path'),
    );
    request.headers.set('x-skotiq-version', _release);
    if (token != null) request.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return (
      response.statusCode,
      text.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(text) as Map<String, dynamic>,
    );
  }

  test('on a server that asks for no token, a client can claim the slot '
      'and is its holder', () async {
    await startServer(open: true);

    final claim = await call(
      'POST',
      '/api/session/claim',
      body: {'clientName': 'Tablet'},
    );
    expect(claim.$1, HttpStatus.ok, reason: '${claim.$2}');

    final status = await call('GET', '/api/session/status');
    expect(status.$2['isYouTheOwner'], isTrue);
    expect(status.$2['mode'], 'operator');
  });

  test(
    'with tokens, the holder is the token that claimed and no other',
    () async {
      await startServer(open: false);

      final claim = await call(
        'POST',
        '/api/session/claim',
        token: 'token-a',
        body: {'clientName': 'Tablet'},
      );
      expect(claim.$1, HttpStatus.ok);

      expect(
        (await call('GET', '/api/session/status', token: 'token-a')).$2,
        containsPair('isYouTheOwner', true),
      );
      expect(
        (await call('GET', '/api/session/status', token: 'token-b')).$2,
        containsPair('mode', 'viewer'),
      );
      final blocked = await call(
        'POST',
        '/api/session/release',
        token: 'token-b',
      );
      expect(blocked.$1, HttpStatus.forbidden);
    },
  );

  test('with tokens, a claim without one is refused before the slot', () async {
    await startServer(open: false);

    final claim = await call(
      'POST',
      '/api/session/claim',
      body: {'clientName': 'Tablet'},
    );
    expect(claim.$1, HttpStatus.unauthorized);
    expect(claim.$2['code'], isNotNull);
    expect(
      (await call('GET', '/api/session/status', token: 'token-a')).$2,
      containsPair('mode', 'unowned'),
    );
  });
}
