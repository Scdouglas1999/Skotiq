// A host with no keyring it can unlock (a headless Linux host, a Pi without
// a Secret Service): the routes that read or write its secrets answer at
// once, in plain words a client shows.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api_server.dart';
import 'package:skotiq_remote_protocol/wire.dart';

/// Answers every call with null; the test reads no profile setting.
class _NoProfileSettings implements ProfileSettingsBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<Object?>.value();
}

/// flutter_secure_storage on Linux with no unlockable Secret Service.
class _NoKeyring implements SecureKeyValueStore {
  Never _fail() => throw PlatformException(
    code: 'Libsecret error',
    message: 'Failed to unlock the keyring',
  );

  @override
  Future<String?> read({required String key}) async => _fail();

  @override
  Future<void> write({required String key, required String value}) async =>
      _fail();

  @override
  Future<void> delete({required String key}) async => _fail();
}

void main() {
  late SkotiqDatabase db;
  late ProviderContainer container;
  late HeadlessApiServer server;
  late HttpClient client;

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        secretsStoreProvider.overrideWithValue(SecretsStore(_NoKeyring())),
        profileSettingsBackendProvider.overrideWithValue(_NoProfileSettings()),
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: '6.0.0', buildNumber: 1),
        ),
      ],
    );
    server = HeadlessApiServer(
      port: 0,
      container: container,
      bindLocalOnly: true,
      authToken: 'admin-token',
    );
    container.read(notificationRouterProvider);
    // Let every transport's load fail before the first request.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    container.dispose();
    await db.close();
  });

  Future<(int, Map<String, dynamic>)> call(
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.actualPort}$path'),
    );
    request.headers.set('x-skotiq-version', '6.0.0');
    request.headers.set('Authorization', 'Bearer admin-token');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('$path did not answer within 5 s'),
    );
    final text = await utf8.decodeStream(response);
    final decoded = text.isEmpty ? null : jsonDecode(text);
    return (
      response.statusCode,
      decoded is Map<String, dynamic> ? decoded : <String, dynamic>{},
    );
  }

  test('each notification transport says at once that the host has no '
      'keyring', () async {
    final (status, body) = await call(
      'GET',
      '/api/settings/notification-transports',
    );
    expect(status, HttpStatus.ok);
    final transports = HostTransportConfig.listFromJson(body);
    expect(transports, hasLength(6));
    for (final entry in transports.values) {
      expect(entry.error, SecretsUnavailableException.message);
    }
  });

  test('the Home Assistant settings say at once that the host has no '
      'keyring', () async {
    final (status, body) = await call('GET', '/api/settings/home-assistant');
    expect(status, HttpStatus.conflict);
    expect(body['code'], 'secrets_unavailable');
    expect(
      ApiErrorBody.tryParse(body)?.message,
      SecretsUnavailableException.message,
    );
  });

  test('a transport save says the host has no keyring', () async {
    final (status, body) = await call(
      'POST',
      '/api/settings/notification-transports/telegram',
      {
        'config': {'chatId': '42'},
        'secrets': {SecretField.telegramBotToken: 'token'},
      },
    );
    expect(status, HttpStatus.conflict);
    expect(
      ApiErrorBody.tryParse(body)?.message,
      SecretsUnavailableException.message,
    );
  });
}
