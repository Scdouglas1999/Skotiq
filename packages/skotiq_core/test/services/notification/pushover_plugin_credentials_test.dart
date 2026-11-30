// The Pushover plugin sends with the Pushover transport's credentials, and an
// install whose plugin kept its own moves them there once.

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';

class _FakeDiagnosticsBackend implements DiagnosticsBackend {
  final StreamController<SkotiqEvent> events =
      StreamController<SkotiqEvent>.broadcast();

  @override
  Stream<SkotiqEvent> get eventStream => events.stream;

  @override
  bool get dispatchPluginNodesLocally => false;

  @override
  Stream<Map<String, dynamic>> get polarAlignmentEvents => const Stream.empty();

  @override
  void dispose() {}

  @override
  Future<LocationSettings> getLocationFromInternet() =>
      throw UnimplementedError('not needed for this test');
}

const _pluginId = 'com.skotiq.examples.pushover';

/// A keyring this computer cannot unlock: every read and write fails.
class _LockedKeyring implements SecureKeyValueStore {
  @override
  Future<String?> read({required String key}) =>
      Future.error(StateError('the keyring is locked'));

  @override
  Future<void> write({required String key, required String value}) =>
      Future.error(StateError('the keyring is locked'));

  @override
  Future<void> delete({required String key}) =>
      Future.error(StateError('the keyring is locked'));
}

class _Install {
  _Install(this.pluginRoot, {SecureKeyValueStore? keyring})
    : keyring = keyring ?? InMemorySecureKeyValueStore();

  final Directory pluginRoot;
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  final SecureKeyValueStore keyring;
  final posts = <Map<String, String>>[];
  final results = <PluginNodeExecutionResult>[];

  PluginStorage storage() => FilePluginStorage(
    _pluginId,
    baseDirectoryProvider: () async => pluginRoot,
  );

  /// What the build before this one left after Configure on the plugin row:
  /// the credentials in the plugin's own storage, under its own keys.
  Future<void> configurePluginAsBefore() async {
    final stored = storage();
    await stored.setString('pushover.apiToken', 'plugin-token');
    await stored.setString('pushover.userKey', 'plugin-user');
  }

  /// One launch: the plugin loads and its node runs once.
  Future<void> launch({
    bool linked = false,
    Future<void> Function(ProviderContainer)? before,
    Future<void> Function(ProviderContainer)? after,
  }) async {
    final backend = _FakeDiagnosticsBackend();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        secretsStoreProvider.overrideWithValue(SecretsStore(keyring)),
        diagnosticsBackendProvider.overrideWithValue(backend),
        if (linked) isRemoteModeProvider.overrideWithValue(true),
      ],
    );
    final host = PluginHost(
      contextFactory: PluginContextFactory(storageFactory: (_) => storage()),
    );
    try {
      await container.read(appSettingsProvider.future);
      await before?.call(container);
      final plugin = PushoverNotificationPlugin(
        credentials: container.read(pushoverPluginCredentialStoreProvider),
        clientBuilder: () => MockClient((request) async {
          posts.add(request.bodyFields);
          return http.Response('{"status":1}', 200);
        }),
      );
      await host.registerPlugin(plugin);
      results.add(
        await PluginNodeExecutor(host: host, registry: host.nodeRegistry).run(
          pluginId: plugin.id,
          nodeTypeId: 'pushover.notify',
          params: const {'title': 'Done', 'message': 'All targets imaged'},
        ),
      );
      await after?.call(container);
    } finally {
      await host.dispose();
      container.dispose();
      await backend.events.close();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  setUp(() async {
    root = await Directory(
      Platform.environment['TMPDIR'] ?? Directory.systemTemp.path,
    ).createTemp('pushover_plugin_credentials_');
  });
  tearDown(() => root.delete(recursive: true));

  test('credentials the plugin kept move to the Pushover transport once and '
      'leave the plugin storage', () async {
    final install = _Install(root);
    addTearDown(install.db.close);
    await install.configurePluginAsBefore();

    await install.launch(
      after: (container) async {
        final config = await container.read(
          pushoverTransportConfigProvider.future,
        );
        expect(config.apiToken, 'plugin-token');
        expect(config.userKey, 'plugin-user');
        final matrix = await container.read(
          notificationRoutingMatrixProvider.future,
        );
        expect(
          matrix.rules.values.where(
            (r) => r.transports.contains(NotificationTransportKind.pushover),
          ),
          isEmpty,
          reason: 'moving the plugin credentials routes no alert to Pushover',
        );
      },
    );
    expect(install.posts.single['token'], 'plugin-token');
    expect(install.posts.single['user'], 'plugin-user');
    expect(await install.storage().getString('pushover.apiToken'), isNull);
    expect(await install.storage().getString('pushover.userKey'), isNull);

    // The next launch sends with the transport's, and a change there is what
    // the plugin uses.
    await install.launch(
      before: (container) async {
        final config = await container.read(
          pushoverTransportConfigProvider.future,
        );
        await container
            .read(pushoverTransportConfigProvider.notifier)
            .save(config.copyWith(apiToken: 'edited-token'));
      },
    );
    expect(install.posts.last['token'], 'edited-token');
    expect(install.posts.last['user'], 'plugin-user');
  });

  test('credentials the transport already holds are never replaced', () async {
    final install = _Install(root);
    addTearDown(install.db.close);
    final secrets = SecretsStore(install.keyring);
    await secrets.write(SecretField.pushoverApiToken, 'transport-token');
    await secrets.write(SecretField.pushoverUserKey, 'transport-user');
    await install.configurePluginAsBefore();

    await install.launch();

    expect(install.posts.single['token'], 'transport-token');
    expect(install.posts.single['user'], 'transport-user');
    expect(await secrets.read(SecretField.pushoverApiToken), 'transport-token');
    expect(await install.storage().getString('pushover.apiToken'), isNull);
  });

  test('a linked client leaves the plugin storage and sends nothing', () async {
    final install = _Install(root);
    addTearDown(install.db.close);
    await install.configurePluginAsBefore();

    await install.launch(linked: true);

    expect(install.posts, isEmpty);
    expect(
      await install.storage().getString('pushover.apiToken'),
      'plugin-token',
    );
    expect(
      await SecretsStore(install.keyring).has(SecretField.pushoverApiToken),
      isFalse,
    );
  });

  test('a keyring that cannot be unlocked keeps the plugin loaded and its '
      'stored credentials where they are, and the node fails', () async {
    final install = _Install(root, keyring: _LockedKeyring());
    addTearDown(install.db.close);
    await install.configurePluginAsBefore();

    await install.launch();

    expect(install.posts, isEmpty);
    expect(install.results.single.success, isFalse);
    expect(
      await install.storage().getString('pushover.apiToken'),
      'plugin-token',
    );
    expect(
      await install.storage().getString('pushover.userKey'),
      'plugin-user',
    );
  });
}
