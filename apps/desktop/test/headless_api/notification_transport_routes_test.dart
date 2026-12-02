// The host's notification transports over the real server with real tokens:
// an admin link reads each config without its secrets and writes them
// write-only; any lesser link is refused.

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_remote_protocol/wire.dart' show ApiScope;
import 'package:skotiq_desktop/headless_api_server.dart';

import 'handler_test_helpers.dart';

class _MockProfileSettingsBackend extends Mock
    implements ProfileSettingsBackend {}

class _RecordingConfigs implements NotificationTransportConfigs {
  _RecordingConfigs(this._local);

  final NotificationTransportConfigs _local;
  final tested = <NotificationTransportKind>[];
  int pushTests = 0;

  @override
  Future<C> load<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
  ) => _local.load(storage);

  @override
  Future<C> save<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C config, {
    required C loaded,
  }) => _local.save(storage, config, loaded: loaded);

  @override
  Future<NotificationResult> sendTest(NotificationTransportKind kind) async {
    tested.add(kind);
    return NotificationResult.fail('smtp.example.com refused the login');
  }

  @override
  Future<void> sendTestPush() async {
    pushTests++;
    throw StateError('No push transport is listening.');
  }
}

const _password = 'hunter2-smtp';
const _botToken = '123:telegram-secret';
const _hookUrl = 'https://hooks.example.com/secret-path';

void main() {
  late SkotiqDatabase db;
  late ProviderContainer container;
  late HeadlessApiServer server;
  late HttpClient client;
  late SecretsStore secrets;
  late _RecordingConfigs configs;

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    secrets = SecretsStore(InMemorySecureKeyValueStore());
    await secrets.write(SecretField.emailPassword, _password);
    await secrets.write(SecretField.telegramBotToken, _botToken);
    await secrets.write(SecretField.genericWebhookUrl, _hookUrl);
    await secrets.write(
      SecretField.genericWebhookHeaders,
      jsonEncode({'Authorization': 'Bearer header-secret'}),
    );
    await db.settingsDao.setSettings({
      'notification_secrets_migrated_v2': 'true',
      'notification_legacy_credentials_carried_v1': 'true',
      'notification_transport_email': jsonEncode(
        const EmailTransportConfig(
          smtpHost: 'smtp.example.com',
          username: 'astro',
          fromAddress: 'rig@example.com',
          toAddress: 'me@example.com',
        ).toJson(),
      ),
      'notification_transport_telegram': jsonEncode(
        const TelegramTransportConfig(chatId: '42').toJson(),
      ),
    });
    final profileBackend = _MockProfileSettingsBackend();
    when(() => profileBackend.getLocation()).thenAnswer((_) async => null);
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        secretsStoreProvider.overrideWithValue(secrets),
        profileSettingsBackendProvider.overrideWithValue(profileBackend),
        appVersionProvider.overrideWithValue(
          const AppVersionInfo(version: '6.0.0', buildNumber: 1),
        ),
        notificationTransportConfigsProvider.overrideWith((ref) {
          configs = _RecordingConfigs(localNotificationTransportConfigs(ref));
          return configs;
        }),
      ],
    );
    container.read(notificationTransportConfigsProvider);
    server = HeadlessApiServer(
      port: 0,
      container: container,
      bindLocalOnly: true,
      authToken: 'admin-token',
      scopedAuthTokens: const {
        'control-token': ApiScope.control,
        'view-token': ApiScope.view,
      },
      webSocketHeartbeatInterval: const Duration(hours: 1),
      webSocketHeartbeatTimeout: const Duration(hours: 2),
    );
    await server.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
    container.dispose();
    await db.close();
  });

  Future<(int, Map<String, dynamic>, String)> call(
    String token,
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.actualPort}$path'),
    );
    request.headers.set('x-skotiq-version', '6.0.0');
    request.headers.set('Authorization', 'Bearer $token');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    final decoded = text.isEmpty ? null : jsonDecode(text);
    return (
      response.statusCode,
      decoded is Map<String, dynamic> ? decoded : <String, dynamic>{},
      text,
    );
  }

  const transports = '/api/settings/notification-transports';

  test('an admin link reads each config and which secrets are set, never '
      'a secret', () async {
    final (status, body, text) = await call('admin-token', 'GET', transports);
    expect(status, HttpStatus.ok);
    for (final secret in [
      _password,
      _botToken,
      _hookUrl,
      'header-secret',
      'secret-path',
    ]) {
      expect(text, isNot(contains(secret)));
    }
    final list = HostTransportConfig.listFromJson(body);
    final email = list[NotificationTransportKind.email]!;
    expect(email.config['smtpHost'], 'smtp.example.com');
    expect(email.config['password'], '');
    expect(email.secretsSet, {SecretField.emailPassword});
    expect(list[NotificationTransportKind.telegram]!.secretsSet, {
      SecretField.telegramBotToken,
    });
    expect(list[NotificationTransportKind.webhookGeneric]!.secretsSet, {
      SecretField.genericWebhookUrl,
      SecretField.genericWebhookHeaders,
    });
    expect(list[NotificationTransportKind.discord]!.secretsSet, isEmpty);
  });

  test('a secret left out is kept, a new one replaces it, an empty one '
      'clears it', () async {
    final email = const EmailTransportConfig(
      smtpHost: 'smtp2.example.com',
      fromAddress: 'rig@example.com',
      toAddress: 'me@example.com',
    ).toJson();

    var (status, body, text) = await call(
      'admin-token',
      'POST',
      '$transports/email',
      {'config': email},
    );
    expect(status, HttpStatus.ok);
    expect(text, isNot(contains(_password)));
    expect(HostTransportConfig.fromJson(body).secretsSet, {
      SecretField.emailPassword,
    });
    expect(await secrets.read(SecretField.emailPassword), _password);
    final saved = await container.read(emailTransportConfigProvider.future);
    expect(saved.smtpHost, 'smtp2.example.com');
    expect(saved.password, _password);

    (status, body, _) = await call('admin-token', 'POST', '$transports/email', {
      'config': email,
      'secrets': {SecretField.emailPassword: 'new-pass'},
    });
    expect(status, HttpStatus.ok);
    expect(await secrets.read(SecretField.emailPassword), 'new-pass');

    (status, body, _) = await call('admin-token', 'POST', '$transports/email', {
      'config': email,
      'secrets': {SecretField.emailPassword: ''},
    });
    expect(status, HttpStatus.ok);
    expect(HostTransportConfig.fromJson(body).secretsSet, isEmpty);
    expect(await secrets.read(SecretField.emailPassword), '');
  });

  test(
    'the webhook keeps its address and headers unless they are sent',
    () async {
      final (status, _, _) = await call(
        'admin-token',
        'POST',
        '$transports/webhookGeneric',
        {
          'config': {'url': '', 'headers': {}, 'bodyTemplate': '{"t":1}'},
        },
      );
      expect(status, HttpStatus.ok);
      final saved = await container.read(webhookTransportConfigProvider.future);
      expect(saved.url, _hookUrl);
      expect(saved.headers, {'Authorization': 'Bearer header-secret'});
      expect(saved.bodyTemplate, '{"t":1}');
    },
  );

  test('a config that does not read, an unknown secret or transport is '
      'refused', () async {
    final (badPort, _, _) = await call(
      'admin-token',
      'POST',
      '$transports/email',
      {
        'config': {'smtpPort': 70000},
      },
    );
    expect(badPort, HttpStatus.badRequest);
    final (badSecret, _, _) = await call(
      'admin-token',
      'POST',
      '$transports/email',
      {
        'config': const EmailTransportConfig().toJson(),
        'secrets': {SecretField.telegramBotToken: 'x'},
      },
    );
    expect(badSecret, HttpStatus.badRequest);
    final (badKind, _, _) = await call(
      'admin-token',
      'POST',
      '$transports/inApp',
      {'config': <String, Object?>{}},
    );
    expect(badKind, HttpStatus.badRequest);
    expect(await secrets.read(SecretField.emailPassword), _password);
  });

  test('a refused transport body names the field it refuses', () async {
    Future<Map<String, Object?>> refusal(Map<String, Object?> body) async {
      final (status, json, _) = await call(
        'admin-token',
        'POST',
        '$transports/email',
        body,
      );
      return {
        'status': status,
        'body': {...json}..remove('requestId'),
      };
    }

    expect(await refusal({'secrets': 3}), badField('config', 'object'));
    expect(
      await refusal({'config': <String, Object?>{}, 'secrets': 3}),
      badField('secrets', 'object'),
    );
    expect(
      await refusal({
        'config': <String, Object?>{},
        'secrets': {SecretField.emailPassword: 3},
      }),
      badField('secrets.${SecretField.emailPassword}', 'string'),
    );
  });

  test('a test send reports what the host transport answered', () async {
    final (status, body, _) = await call(
      'admin-token',
      'POST',
      '$transports/email/test',
    );
    expect(status, HttpStatus.ok);
    expect(configs.tested, [NotificationTransportKind.email]);
    final result = notificationResultFromJson(body);
    expect(result.success, isFalse);
    expect(result.error, 'smtp.example.com refused the login');

    final (pushStatus, pushBody, _) = await call(
      'admin-token',
      'POST',
      '/api/push/test',
    );
    expect(pushStatus, HttpStatus.ok);
    expect(configs.pushTests, 1);
    expect(
      notificationResultFromJson(pushBody).error,
      'No push transport is listening.',
    );
  });

  test('a control or view link is refused every route', () async {
    for (final token in const ['control-token', 'view-token']) {
      final (getStatus, _, getText) = await call(token, 'GET', transports);
      expect(getStatus, HttpStatus.forbidden);
      expect(getText, isNot(contains(_password)));
      final (postStatus, _, _) = await call(
        token,
        'POST',
        '$transports/email',
        {
          'config': const EmailTransportConfig().toJson(),
          'secrets': {SecretField.emailPassword: 'stolen'},
        },
      );
      expect(postStatus, HttpStatus.forbidden);
      final (testStatus, _, _) = await call(
        token,
        'POST',
        '$transports/email/test',
      );
      expect(testStatus, HttpStatus.forbidden);
      final (pushStatus, _, _) = await call(token, 'POST', '/api/push/test');
      expect(pushStatus, HttpStatus.forbidden);
    }
    expect(await secrets.read(SecretField.emailPassword), _password);
    expect(configs.tested, isEmpty);
    expect(configs.pushTests, 0);
  });
}
