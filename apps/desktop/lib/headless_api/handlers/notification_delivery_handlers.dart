import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf/shelf.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_remote_protocol/wire.dart';

import '../response_helpers.dart';
import '../route_table.dart';
import '../validation.dart';

/// The imaging host's notification transports for a linked client: their
/// configs without the secrets, saving them, and test sends. The secrets
/// are written here and never read back.
class NotificationDeliveryHandlers implements RouteSource {
  NotificationDeliveryHandlers(this.container);

  final ProviderContainer container;

  @override
  Map<ApiEndpoint, Function> get routes => {
    ProfileApi.getNotificationTransports: handleGetTransports,
    ProfileApi.updateNotificationTransport: handleUpdateTransport,
    ProfileApi.testNotificationTransport: handleTestTransport,
    PushApi.sendTest: handleSendTestPush,
  };

  void _logInfo(String message) => container
      .read(loggingServiceProvider)
      .info(message, source: 'NotificationDeliveryHandlers');

  /// Each transport's config provider, by kind.
  static final Map<
    NotificationTransportKind,
    AsyncNotifierProvider<
      TransportConfigNotifier<NotificationTransportConfig>,
      NotificationTransportConfig
    >
  >
  _providers = {
    NotificationTransportKind.email: emailTransportConfigProvider,
    NotificationTransportKind.webhookGeneric: webhookTransportConfigProvider,
    NotificationTransportKind.pushover: pushoverTransportConfigProvider,
    NotificationTransportKind.telegram: telegramTransportConfigProvider,
    NotificationTransportKind.discord: discordTransportConfigProvider,
    NotificationTransportKind.mqtt: mqttTransportConfigProvider,
  };

  NotificationTransportKind _kindOf(String raw) {
    final kind = NotificationTransportKind.fromStorageKey(raw);
    if (kind == null || !_providers.containsKey(kind)) {
      throw BadRequestError(
        field: 'kind',
        expected: _providers.keys.map((k) => k.storageKey).join(', '),
        message: '$raw is not a notification transport with settings',
      );
    }
    return kind;
  }

  TransportConfigNotifier<NotificationTransportConfig> _notifier(
    NotificationTransportKind kind,
  ) => container.read(_providers[kind]!.notifier);

  Future<HostTransportConfig> _shown(NotificationTransportKind kind) =>
      _notifier(kind).shownToClient();

  /// GET /api/settings/notification-transports
  Future<Response> handleGetTransports(Request request) async {
    return jsonOk({
      'transports': {
        for (final kind in _providers.keys)
          kind.storageKey: (await _shown(kind)).toJson(),
      },
    });
  }

  /// POST `/api/settings/notification-transports/<kind>`
  ///
  /// `config` is the transport's config without the secrets; `secrets` holds
  /// the secrets that change, by keyring field. A secret left out keeps its
  /// value; an empty one clears it.
  Future<Response> handleUpdateTransport(
    Request request,
    String rawKind,
  ) async {
    final kind = _kindOf(rawKind);
    _logInfo('[API] POST /api/settings/notification-transports/$rawKind');
    final payload = await readJsonObject(request);
    final configJson = requireObject(payload, 'config');
    final secretsJson = payload['secrets'] ?? const <String, dynamic>{};
    if (secretsJson is! Map<String, dynamic>) {
      throw BadRequestError(field: 'secrets', expected: 'object');
    }
    final notifier = _notifier(kind);
    final storage = notifier.storage;
    final secrets = <String, String>{};
    for (final MapEntry(:key, :value) in secretsJson.entries) {
      if (!storage.secretFields.contains(key)) {
        throw BadRequestError(
          field: 'secrets.$key',
          expected: storage.secretFields.join(', '),
          message: '$key is not a secret of ${storage.label}',
        );
      }
      if (value is! String) {
        throw BadRequestError(field: 'secrets.$key', expected: 'string');
      }
      secrets[key] = value;
    }

    try {
      await notifier.saveFromClient(configJson, secrets);
    } on FormatException catch (error) {
      throw BadRequestError(
        field: 'config',
        expected: 'a valid ${storage.label} configuration',
        message:
            'Could not read the ${storage.label} settings: ${error.message}',
      );
    }
    publishHostMutationFromContainer(
      container,
      entityType: HostMutationEntity.settings,
      action: HostMutationAction.updated,
      extra: const {'namespace': notificationTransportsNamespace},
    );
    return jsonOk((await _shown(kind)).toJson());
  }

  /// POST `/api/settings/notification-transports/<kind>/test`
  Future<Response> handleTestTransport(Request request, String rawKind) async {
    final kind = _kindOf(rawKind);
    _logInfo('[API] POST /api/settings/notification-transports/$rawKind/test');
    // The router takes each config from its provider as it loads.
    await container.read(_providers[kind]!.future);
    final result = await container
        .read(notificationTransportConfigsProvider)
        .sendTest(kind);
    return jsonOk(notificationResultToJson(result));
  }

  /// POST /api/push/test
  Future<Response> handleSendTestPush(Request request) async {
    _logInfo('[API] POST /api/push/test');
    try {
      await container.read(pushNotificationConfigProvider.future);
      await container.read(notificationTransportConfigsProvider).sendTestPush();
      return jsonOk(notificationResultToJson(NotificationResult.ok()));
    } on StateError catch (error) {
      return jsonOk(
        notificationResultToJson(NotificationResult.fail(error.message)),
      );
    }
  }
}
