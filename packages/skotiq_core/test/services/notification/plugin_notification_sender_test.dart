// The bundled Pushover and Discord plugins send through the app's Pushover
// and Discord transports: one POST each, the message as the node built it.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/src/services/notification/transports/discord_transport.dart';
import 'package:skotiq_core/src/services/notification/transports/pushover_transport.dart';
import 'package:skotiq_plugins/skotiq_plugins.dart';

final class _Credentials implements PushoverCredentialStore {
  @override
  Future<PushoverCredentials?> read() async =>
      (apiToken: 'token', userKey: 'user');

  @override
  Future<bool> adopt(PushoverCredentials credentials) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('plugin nodes post through the app transports', () async {
    final posts = <http.Request>[];
    MockClient answering(http.Response Function(http.Request) answer) =>
        MockClient((request) async {
          posts.add(request);
          return answer(request);
        });
    final pushover = PushoverTransport(
      config: const PushoverTransportConfig(),
      httpClient: answering(
        (_) => http.Response('{"status":1,"request":"req-7"}', 200),
      ),
    );
    final discord = DiscordTransport(
      config: const DiscordTransportConfig(),
      httpClient: answering((_) => http.Response('nope', 400)),
    );
    final host = PluginHost(
      contextFactory: PluginContextFactory(
        storageFactory: (_) => InMemoryPluginStorage(),
      ),
    );
    final container = ProviderContainer(
      overrides: [
        pluginHostProvider.overrideWithValue(host),
        pushoverCredentialStoreProvider.overrideWithValue(_Credentials()),
        pluginNotificationHookProvider.overrideWithValue(
          pluginNotificationSender(pushover: pushover, discord: discord),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(host.dispose);
    await container.read(pluginRegistrationProvider.future);
    final executor = PluginNodeExecutor(
      host: host,
      registry: host.nodeRegistry,
    );

    final sent = await executor.run(
      pluginId: 'com.skotiq.examples.pushover',
      nodeTypeId: 'pushover.notify',
      params: const {'title': 'Flip', 'message': 'Done', 'priority': -2},
    );
    expect(sent.success, isTrue);
    expect(
      posts.single.url,
      Uri.parse('https://api.pushover.net/1/messages.json'),
    );
    expect(posts.single.bodyFields, {
      'token': 'token',
      'user': 'user',
      'title': 'Flip',
      'message': 'Done',
      'priority': '-2',
    });

    posts.clear();
    final refused = await executor.run(
      pluginId: 'com.skotiq.examples.discord_webhook',
      nodeTypeId: 'discord.webhook',
      params: const {
        'webhookUrl': 'https://discord.com/api/webhooks/1/abc',
        'content': 'Frame saved',
      },
    );
    expect(refused.success, isFalse);
    expect(
      posts.single.url,
      Uri.parse('https://discord.com/api/webhooks/1/abc'),
    );
    expect(posts.single.body, '{"content":"Frame saved"}');
  });
}
