// Whether TNS can be queried is the imaging host's answer: its Science
// settings name the bot and its secrets store holds the API key. A linked
// client asks the host and never reads its own keyring for it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/notification_router_provider.dart';
import 'package:skotiq_core/src/providers/science_provider.dart';
import 'package:skotiq_core/src/services/science/science_settings.dart';
import 'package:skotiq_core/src/providers/transient_alert_provider.dart';
import 'package:skotiq_core/src/services/notification/secrets_store.dart';
import '../harness/linked_host.dart';

class _Science extends ScienceSettingsNotifier {
  _Science(this.configured);
  final bool configured;

  @override
  Future<ScienceSettings> build() async => ScienceSettings(
    tnsBotId: configured ? 42 : 0,
    tnsBotName: configured ? 'skotiq-bot' : '',
  );
}

class _MockNetworkBackend extends MockLinkedBackend {}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

Future<SecretsStore> _secrets({required bool withKey}) async {
  final store = SecretsStore(InMemorySecureKeyValueStore());
  if (withKey) await store.write(SecretField.tnsApiKey, 'key');
  return store;
}

void main() {
  test('here, ready needs the bot and the key', () async {
    for (final (bot, key, ready) in [
      (true, true, true),
      (true, false, false),
      (false, true, false),
    ]) {
      final container = ProviderContainer(
        overrides: [
          scienceSettingsProvider.overrideWith(() => _Science(bot)),
          secretsStoreProvider.overrideWithValue(await _secrets(withKey: key)),
        ],
      );
      addTearDown(container.dispose);
      expect(
        await container.read(tnsCredentialsReadyProvider.future),
        ready,
        reason: 'bot $bot, key $key',
      );
    }
  });

  group('a linked client', () {
    Future<ProviderContainer> linked({required bool hostReady}) async {
      final backend = _MockNetworkBackend();
      when(
        () => backend.host.transients.tnsCredentialsReady(),
      ).thenAnswer((_) async => hostReady);
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, backend),
          ),
          // This client's own Science settings and keyring hold the
          // opposite of the host's answer.
          scienceSettingsProvider.overrideWith(() => _Science(!hostReady)),
          secretsStoreProvider.overrideWithValue(
            await _secrets(withKey: !hostReady),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('reads ready when the host has the key', () async {
      final container = await linked(hostReady: true);
      expect(await container.read(tnsCredentialsReadyProvider.future), isTrue);
    });

    test('reads not ready when the host lacks the key', () async {
      final container = await linked(hostReady: false);
      expect(await container.read(tnsCredentialsReadyProvider.future), isFalse);
    });
  });

  group('ScienceSettings.tnsCredentials', () {
    test('reads every TNS field and the key it is given', () {
      final creds = const ScienceSettings(
        tnsBotId: 42,
        tnsBotName: 'skotiq-bot',
        tnsReportingGroupId: 7,
        tnsDataSourceId: 9,
        tnsReporterName: 'A. Observer',
        observerName: 'Someone Else',
        tnsUseSandbox: true,
      ).tnsCredentials(apiKey: 'key');
      expect(creds.botId, 42);
      expect(creds.botName, 'skotiq-bot');
      expect(creds.reportingGroupId, 7);
      expect(creds.dataSourceId, 9);
      expect(creds.reporterName, 'A. Observer');
      expect(creds.apiKey, 'key');
      expect(creds.useSandbox, isTrue);
      expect(creds.isComplete, isTrue);
    });

    test('an empty TNS reporter falls back to the observer name', () {
      final creds = const ScienceSettings(
        observerName: 'Someone Else',
      ).tnsCredentials(apiKey: '');
      expect(creds.reporterName, 'Someone Else');
    });
  });
}
