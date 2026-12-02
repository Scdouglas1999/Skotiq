import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_desktop/headless_api/handlers/transient_handlers.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:skotiq_core/backend.dart';

import 'handler_test_helpers.dart';

class _BrokenKeyring implements SecureKeyValueStore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      Future<Never>.error(StateError('keyring locked'));
}

class _BotScience extends ScienceSettingsNotifier {
  @override
  Future<ScienceSettings> build() async =>
      const ScienceSettings(tnsBotId: 42, tnsBotName: 'skotiq-bot');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TransientHandlers', () {
    late ProviderContainer container;
    late TransientHandlers handlers;
    late SkotiqDatabase database;

    setUp(() {
      database = SkotiqDatabase.forTesting(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(database)],
      );
      handlers = TransientHandlers(container);
    });

    tearDown(() async {
      container.dispose();
      await database.close();
    });

    test('a refused TNS key body names the key field', () async {
      final cases = <(Object, Object?)>[
        ({}, badField('apiKey', 'string')),
        (
          {'apiKey': '   '},
          badField('apiKey', 'a non-empty key', error: 'Invalid request'),
        ),
      ];
      for (final (body, answer) in cases) {
        expect(
          await refusalOf(
            handlers.handleStoreTnsApiKey(
              Request(
                'PUT',
                Uri.parse('http://localhost/api/transients/tns-key'),
                body: jsonEncode(body),
              ),
            ),
          ),
          answer,
          reason: '$body',
        );
      }
    });

    test('get settings returns JSON defaults', () async {
      final response = await translateHandlerErrors(
        handlers.handleGetSettings(
          Request('GET', Uri.parse('http://localhost/api/transients/settings')),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['settings'], isA<Map>());
    });

    test('get settings says whether this host can query TNS', () async {
      final secrets = SecretsStore(InMemorySecureKeyValueStore());
      final host = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          secretsStoreProvider.overrideWithValue(secrets),
          scienceSettingsProvider.overrideWith(_BotScience.new),
        ],
      );
      addTearDown(host.dispose);
      final hostHandlers = TransientHandlers(host);

      Future<Object?> tnsReady() async {
        final response = await hostHandlers.handleGetSettings(
          Request('GET', Uri.parse('http://localhost/api/transients/settings')),
        );
        return (jsonDecode(await response.readAsString()) as Map)['tnsReady'];
      }

      expect(await tnsReady(), isFalse);
      await secrets.write(SecretField.tnsApiKey, 'key');
      expect(await tnsReady(), isTrue);
    });

    test(
      'a linked client reads the host settings route as TNS readiness',
      () async {
        final secrets = SecretsStore(InMemorySecureKeyValueStore());
        final host = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(database),
            secretsStoreProvider.overrideWithValue(secrets),
            scienceSettingsProvider.overrideWith(_BotScience.new),
          ],
        );
        addTearDown(host.dispose);
        final hostHandlers = TransientHandlers(host);
        final server = await shelf_io.serve(
          (request) => hostHandlers.handleGetSettings(request),
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));
        // The test binding answers every HttpClient with a 400; this one
        // talks to the loopback server.
        await HttpOverrides.runWithHttpOverrides(() async {
          final client = NetworkBackend(
            serverHost: '127.0.0.1',
            serverPort: server.port,
            webSocketPort: server.port,
            autoConnectWebSocket: false,
          );
          addTearDown(client.dispose);

          expect(
            await client.remoteHost!.transients.tnsCredentialsReady(),
            isFalse,
          );
          await secrets.write(SecretField.tnsApiKey, 'key');
          expect(
            await client.remoteHost!.transients.tnsCredentialsReady(),
            isTrue,
          );
        }, _LoopbackHttp());
      },
    );

    test(
      "a linked client's TNS key lands in the host keyring over the link",
      () async {
        final secrets = SecretsStore(InMemorySecureKeyValueStore());
        final host = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(database),
            secretsStoreProvider.overrideWithValue(secrets),
            scienceSettingsProvider.overrideWith(_BotScience.new),
          ],
        );
        addTearDown(host.dispose);
        final hostHandlers = TransientHandlers(host);
        final server = await shelf_io.serve(
          (request) => translateHandlerErrors(switch (request.url.path) {
            'api/transients/tns-key' when request.method == 'PUT' =>
              hostHandlers.handleStoreTnsApiKey(request),
            'api/transients/tns-key' => hostHandlers.handleGetTnsApiKeyState(
              request,
            ),
            _ => hostHandlers.handleGetSettings(request),
          }),
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));
        await HttpOverrides.runWithHttpOverrides(() async {
          final client = NetworkBackend(
            serverHost: '127.0.0.1',
            serverPort: server.port,
            webSocketPort: server.port,
            autoConnectWebSocket: false,
          );
          addTearDown(client.dispose);

          expect(
            await client.remoteHost!.transients.tnsApiKeyStored(),
            isFalse,
          );
          await client.remoteHost!.transients.storeTnsApiKey(
            '  fake-test-key  ',
          );
          expect(await secrets.read(SecretField.tnsApiKey), 'fake-test-key');
          expect(await client.remoteHost!.transients.tnsApiKeyStored(), isTrue);
          expect(
            await client.remoteHost!.transients.tnsCredentialsReady(),
            isTrue,
          );
        }, _LoopbackHttp());
      },
    );

    test(
      'a TNS key the host keyring refuses is a 503 naming the host',
      () async {
        final host = ProviderContainer(
          overrides: [
            databaseProvider.overrideWithValue(database),
            secretsStoreProvider.overrideWithValue(
              SecretsStore(_BrokenKeyring()),
            ),
          ],
        );
        addTearDown(host.dispose);

        final response = await translateHandlerErrors(
          TransientHandlers(host).handleStoreTnsApiKey(
            Request(
              'PUT',
              Uri.parse('http://localhost/api/transients/tns-key'),
              body: jsonEncode({'apiKey': 'fake-test-key'}),
            ),
          ),
        );

        expect(response.statusCode, HttpStatus.serviceUnavailable);
        final text = await response.readAsString();
        expect(text, contains('imaging computer could not store the key'));
        expect(text, isNot(contains('fake-test-key')));
      },
    );

    test('an empty TNS key is refused', () async {
      final response = await translateHandlerErrors(
        handlers.handleStoreTnsApiKey(
          Request(
            'PUT',
            Uri.parse('http://localhost/api/transients/tns-key'),
            body: jsonEncode({'apiKey': '   '}),
          ),
        ),
      );

      expect(response.statusCode, HttpStatus.badRequest);
    });

    test('get settings answers when the keyring cannot be read', () async {
      final host = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          secretsStoreProvider.overrideWithValue(
            SecretsStore(_BrokenKeyring()),
          ),
          scienceSettingsProvider.overrideWith(_BotScience.new),
        ],
      );
      addTearDown(host.dispose);

      final response = await translateHandlerErrors(
        TransientHandlers(host).handleGetSettings(
          Request('GET', Uri.parse('http://localhost/api/transients/settings')),
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['tnsReady'], isFalse);
      expect(body['settings'], isA<Map>());
    });

    test(
      'update settings malformed payload returns JSON internal error',
      () async {
        final response = await translateHandlerErrors(
          handlers.handleUpdateSettings(
            Request(
              'POST',
              Uri.parse('http://localhost/api/transients/settings'),
              body: '{',
            ),
          ),
        );

        expect(
          response.statusCode,
          anyOf(HttpStatus.badRequest, HttpStatus.internalServerError),
        );
        expect(response.headers['content-type'], 'application/json');
        final body = jsonDecode(await response.readAsString()) as Map;
        expect(body['error'], isA<String>());
      },
    );

    test('queue transient returns JSON state', () async {
      final response = await translateHandlerErrors(
        handlers.handleQueueTransient(
          Request(
            'POST',
            Uri.parse('http://localhost/api/transients/t-1/queue'),
          ),
          't-1',
        ),
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], 'application/json');
      final body = jsonDecode(await response.readAsString()) as Map;
      expect(body['status'], 'queued');
      expect(body['alertId'], 't-1');
      expect(body['queuedCount'], 1);
      expect(
        await database.settingsDao.getSetting('transient_alert_state_t-1'),
        'queued',
      );
    });

    test('generic alert states survive handler recreation', () async {
      final update = await translateHandlerErrors(
        handlers.handleUpdateState(
          Request(
            'POST',
            Uri.parse('http://localhost/api/transients/t-2/state'),
            body: '{"state":"observed"}',
          ),
          't-2',
        ),
      );
      expect(update.statusCode, HttpStatus.ok);

      container.invalidate(transientAlertStatesProvider);
      final recreated = TransientHandlers(container);
      final response = await translateHandlerErrors(
        recreated.handleGetStates(
          Request('GET', Uri.parse('http://localhost/api/transients/states')),
        ),
      );
      final body = jsonDecode(await response.readAsString()) as Map;
      expect((body['states'] as Map)['t-2'], 'observed');
    });
  });
}

class _LoopbackHttp extends HttpOverrides {}
