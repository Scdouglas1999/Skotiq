// The bundled Discord and Pushover nodes send through the notification hook
// the app installs, with the message exactly as the node built it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';

final class _RecordingHook implements PluginNotificationHook {
  final pushovers = <PluginPushoverMessage>[];
  final discords = <(Uri, Map<String, dynamic>)>[];

  @override
  Future<PluginNotificationResult> sendPushover(
    PluginPushoverMessage message,
  ) async {
    pushovers.add(message);
    return const PluginNotificationResult.sent(requestId: 'req-1');
  }

  @override
  Future<PluginNotificationResult> sendDiscord(
    Uri webhook,
    Map<String, dynamic> payload,
  ) async {
    discords.add((webhook, payload));
    return const PluginNotificationResult.failed('Discord said no');
  }
}

final class _Credentials implements PushoverCredentialStore {
  @override
  Future<PushoverCredentials?> read() async =>
      (apiToken: 'token', userKey: 'user');

  @override
  Future<bool> adopt(PushoverCredentials credentials) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the app hook reaches both plugins and their nodes send through it',
    () async {
      final hook = _RecordingHook();
      final host = PluginHost(
        contextFactory: PluginContextFactory(
          storageFactory: (_) => InMemoryPluginStorage(),
        ),
      );
      final container = ProviderContainer(
        overrides: [
          pluginHostProvider.overrideWithValue(host),
          pushoverCredentialStoreProvider.overrideWithValue(_Credentials()),
          pluginNotificationHookProvider.overrideWithValue(hook),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(host.dispose);
      await container.read(pluginRegistrationProvider.future);

      final executor = PluginNodeExecutor(
        host: host,
        registry: host.nodeRegistry,
      );
      final pushover = await executor.run(
        pluginId: 'com.skotiq.examples.pushover',
        nodeTypeId: 'pushover.notify',
        params: const {'title': 'Flip', 'message': 'Done', 'priority': -2},
      );
      expect(pushover.success, isTrue);
      final sent = hook.pushovers.single;
      expect(
        (sent.apiToken, sent.userKey, sent.title, sent.message),
        ('token', 'user', 'Flip', 'Done'),
      );
      expect(sent.priority, -2);
      expect(sent.device, isNull);

      final discord = await executor.run(
        pluginId: 'com.skotiq.examples.discord_webhook',
        nodeTypeId: 'discord.webhook',
        params: const {
          'webhookUrl': 'https://discord.com/api/webhooks/1/abc',
          'content': 'Frame saved',
          'username': 'Rig',
        },
      );
      expect(discord.success, isFalse);
      final (url, payload) = hook.discords.single;
      expect(url, Uri.parse('https://discord.com/api/webhooks/1/abc'));
      expect(payload, {'username': 'Rig', 'content': 'Frame saved'});
    },
  );

  test('without an app hook a plugin posts itself', () async {
    final requests = <http.Request>[];
    final plugin = DiscordWebhookPlugin(
      clientBuilder: () => MockClient((request) async {
        requests.add(request);
        return http.Response('', 204);
      }),
    );
    final result = await plugin.notifications.sendDiscord(
      Uri.parse('https://discord.com/api/webhooks/1/abc'),
      {'content': 'x'},
    );
    expect(result.ok, isTrue);
    expect(requests.single.body, '{"content":"x"}');
  });
}
