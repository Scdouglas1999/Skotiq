// Riverpod wiring for the NotificationRouter.
//
// Storage layout:
//   * Non-secret config (host, port, from-address, etc.) → key-value
//     `SettingsDao` blob per transport.
//   * Secret config (passwords, tokens, webhook URLs, user-keys) →
//     `flutter_secure_storage` via [SecretsStore].
//
// Key-value DAO entries:
//   * `notification_routing_matrix`       -> NotificationRoutingMatrix.toJson()
//   * `notification_transport_email`      -> EmailTransportConfig.toJson() (no password)
//   * `notification_transport_webhookGeneric` -> WebhookTransportConfig.toJson()
//                                            (no URL/auth headers)
//   * `notification_transport_pushover`   -> PushoverTransportConfig.toJson() (no tokens)
//   * `notification_transport_telegram`   -> TelegramTransportConfig.toJson() (no bot token)
//   * `notification_transport_discord`    -> DiscordTransportConfig.toJson() (no webhook URL)
//   * `notification_transport_mqtt`       -> MqttTransportConfig.toJson() (no password)
//   * `notification_secrets_migrated_v2`  -> 'true' once one-shot migration done.
//   * `notification_legacy_credentials_carried_v1` -> 'true' once the
//     pre-router Discord/Pushover credentials have been carried over.
//
// The transport configs are the only credentials anything sends with. The
// `discordWebhook` / `pushoverKey` / `pushoverUser` app settings are what the
// app sent with before the router existed; they stay as the wire a linked
// client edits the host's Discord/Pushover config through (app settings sync
// to the host, the keyring does not), and this file keeps the two in step.
//
// We deliberately keep one key per transport so a corrupt blob in one
// (say, the user pasted invalid JSON into a webhook header field) only
// disables that one transport rather than the whole routing system.

import 'async_scope.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/daos/settings_dao.dart';
import '../models/notification/notification_categories.dart';
import '../models/notification/transport_configs.dart';
import '../services/notification/notification_router.dart';
import '../services/notification/secrets_store.dart';
import '../services/notification/transports/discord_transport.dart';
import '../services/notification/transports/email_transport.dart';
import '../services/notification/transports/in_app_transport.dart';
import '../services/notification/transports/mqtt_transport.dart';
import '../services/notification/transports/notification_transport.dart';
import '../services/notification/transports/pushover_transport.dart';
import '../services/notification/transports/system_push_transport.dart';
import '../services/notification/transports/telegram_transport.dart';
import '../services/notification/transports/webhook_transport.dart';
import '../backend/network_backend.dart' show HostNotifications;
import '../models/backend/host_mutation_event.dart';
import '../models/notification/host_transport_config.dart';
import 'backend_provider.dart';
import 'host_role.dart';
import 'host_settings/credential_settings.dart' show credentialSetMarker;
import 'current_screen_provider.dart';
import 'database_provider.dart';
import 'push_notification_provider.dart';
import 'settings_provider.dart';
import 'ui_notification_provider.dart';
import '../settings/setting.dart';
import '../settings/store_settings.dart';
import '../utils/logging_service.dart';

/// Serializes persistence operations while still returning an independent
/// future to each caller. Notification settings are edited from several
/// controls on the same screen; without a queue, two rapid read-modify-write
/// operations can both start from the same snapshot and silently lose one
/// of the user's changes.
mixin _SerializedAsyncWrites<T> on AsyncNotifier<T> {
  Future<void> _writeTail = Future<void>.value();

  Future<R> serializeWrite<R>(Future<R> Function() operation) {
    final completer = Completer<R>();
    _writeTail = _writeTail.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}

/// Persist a config whose credentials live in the OS keyring.
///
/// Secure storage and SQLite cannot share a transaction. Snapshotting and
/// restoring the prior credentials gives the operation transactional
/// semantics from the user's perspective when the ordinary config write
/// fails after a keyring write has succeeded.
Future<void> _persistConfigWithSecrets({
  required SettingsDao dao,
  required SecretsStore secrets,
  required Setting<String?> row,
  required String encodedConfig,
  required Map<String, String> secretValues,
}) async {
  final previousValues = <String, String>{};
  for (final field in secretValues.keys) {
    previousValues[field] = await secrets.read(field);
  }

  final writtenFields = <String>[];
  try {
    for (final entry in secretValues.entries) {
      await secrets.write(entry.key, entry.value);
      writtenFields.add(entry.key);
    }
    await dao.write(row, encodedConfig);
  } catch (error, stackTrace) {
    for (final field in writtenFields.reversed) {
      try {
        await secrets.write(field, previousValues[field] ?? '');
      } catch (rollbackError) {
        Log.error(
          '[NotificationProviders] Could not roll back $field after a '
          'config save failed: $rollbackError',
          source: 'NotificationProviders',
          error: rollbackError,
        );
      }
    }
    Error.throwWithStackTrace(error, stackTrace);
  }
}

/// Overridable provider for the platform secrets store. Production
/// (apps/desktop, apps/mobile) uses [SecretsStore.platformDefault]; tests
/// override this with a fake backing store.
final secretsStoreProvider = Provider<SecretsStore>((ref) {
  return SecretsStore.platformDefault();
});

/// One-shot migration: moves plaintext secrets out of `app_settings`
/// blobs and into the secure store. Runs on first `notificationRouter`
/// build and is idempotent. Exposed as a provider so the app shell can
/// `ref.read` it during startup if it wants to surface migration
/// progress / errors.
final notificationSecretsMigrationProvider = FutureProvider<bool>((ref) async {
  final dao = ref.read(settingsDaoProvider);
  final store = ref.read(secretsStoreProvider);
  return store.migrateFromPlaintext(dao);
});

/// The routing rows the pre-router senders posted every message of: the
/// built-in alerts travel under `custom`, the morning message under
/// `darkroomDraftReady`.
const _legacySenderRows = [
  NotificationCategory.custom,
  NotificationCategory.darkroomDraftReady,
];

/// One-time carry-over for an install that configured Discord or Pushover
/// before the router existed, so it keeps receiving what it received.
///
/// The credential goes into the transport's keyring slot unless that slot
/// already holds one (a stored credential is never replaced or blanked), and
/// the transport is added to the rows the old senders posted under. Runs
/// before the Discord, Pushover and matrix configs are first read on the
/// host. A linked client skips it: its local database is not the host's.
///
/// A failure is logged and retried on the next launch; it must not take the
/// transport configs down with it.
final legacyNotificationCredentialsProvider = FutureProvider<void>((ref) async {
  // A linked client's settings rows are the host's and its keyring is its
  // own: neither migration is its to run.
  if (ref.read(isRemoteModeProvider)) return;
  await ref.read(notificationSecretsMigrationProvider.future);
  final dao = ref.read(settingsDaoProvider);
  final secrets = ref.read(secretsStoreProvider);
  try {
    if (await dao.read(StoreSettings.legacyNotificationCredentialsCarried)) {
      return;
    }
    final settings = await ref.read(appSettingsProvider.future);
    final webhook = settings.discordWebhook.trim();
    final token = settings.pushoverKey.trim();
    final user = settings.pushoverUser.trim();
    final carried = <NotificationTransportKind>[];

    if (webhook.isNotEmpty) {
      if (!await secrets.has(SecretField.discordWebhookUrl)) {
        await secrets.write(SecretField.discordWebhookUrl, webhook);
      }
      carried.add(NotificationTransportKind.discord);
    }
    if (token.isNotEmpty && user.isNotEmpty) {
      if (!await secrets.has(SecretField.pushoverApiToken) &&
          !await secrets.has(SecretField.pushoverUserKey)) {
        await secrets.write(SecretField.pushoverApiToken, token);
        await secrets.write(SecretField.pushoverUserKey, user);
      }
      carried.add(NotificationTransportKind.pushover);
    }

    if (carried.isNotEmpty) {
      final raw = await dao.read(StoreSettings.notificationRouting);
      var matrix = raw == null
          ? NotificationRoutingMatrix.defaults()
          : NotificationRoutingMatrix.fromJson(
              jsonDecode(raw) as Map<String, dynamic>,
            );
      for (final row in _legacySenderRows) {
        final rule = matrix.ruleFor(row);
        matrix = matrix.withRule(
          row,
          rule.copyWith(
            transports: [
              ...rule.transports,
              for (final kind in carried)
                if (!rule.transports.contains(kind)) kind,
            ],
          ),
        );
      }
      await dao.write(
        StoreSettings.notificationRouting,
        jsonEncode(matrix.toJson()),
      );
    }
    await dao.write(StoreSettings.legacyNotificationCredentialsCarried, true);
  } catch (e, stackTrace) {
    Log.error(
      '[NotificationProviders] Could not carry the earlier Discord/Pushover '
      'settings into notification routing: $e',
      source: 'NotificationProviders',
      error: e,
      stackTrace: stackTrace,
    );
  }
});

/// Keeps the app-settings copy of a credential in step after a transport
/// save, but only where one already exists: a secret is never copied out of
/// the keyring into app settings (which ride export and backup) for the first
/// time.
Future<void> _mirrorToAppSettings(
  List<({String current, String value, Future<void> Function(String) set})>
  fields,
) async {
  if (fields.every((f) => f.current.isEmpty)) return;
  try {
    for (final field in fields) {
      if (field.current != field.value) await field.set(field.value);
    }
  } catch (e) {
    Log.warning(
      '[NotificationProviders] Could not update the app-settings copy of a '
      'transport credential: $e',
      source: 'NotificationProviders',
    );
  }
}

// Per-transport config notifiers

/// What sets one transport's stored config apart from the others: its row,
/// the keyring fields its secrets live in, and how the two are put together.
class TransportStorage<C extends NotificationTransportConfig> {
  const TransportStorage({
    required this.kind,
    required this.label,
    required this.identityName,
    required this.empty,
    required this.fromJson,
    required this.secretFields,
    required this.withoutSecrets,
    required this.secretsOf,
    required this.withSecrets,
    required this.withHiddenSecrets,
    this.carriesLegacyCredentials = false,
    this.afterSave,
  });

  final NotificationTransportKind kind;

  /// "Email", as the corrupt and not-loaded messages name it.
  final String label;

  /// The name the store-changed-while-saving message uses.
  final String identityName;

  final C empty;
  final C Function(Map<String, dynamic> json) fromJson;

  /// The keyring fields read when the config loads, in order.
  final List<String> secretFields;

  /// The config as written to the settings row.
  final C Function(C config) withoutSecrets;

  /// The keyring values a save writes.
  final Map<String, String> Function(C config) secretsOf;

  /// The stored config with the keyring values of [secretFields] put back.
  final C Function(C base, Map<String, String> secrets) withSecrets;

  /// The stored config as a client of the host sees it: each secret in
  /// [set] reads as [credentialSetMarker], the rest are empty.
  final C Function(C base, Set<String> set) withHiddenSecrets;

  /// Waits for the pre-router Discord/Pushover carry-over before loading.
  final bool carriesLegacyCredentials;

  final Future<void> Function(Ref ref, C config)? afterSave;

  OptionalTextSetting get row => StoreSettings.notificationTransport(kind);

  C decode(String raw) {
    try {
      return fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (e, stackTrace) {
      Log.error(
        '[NotificationProviders] Bad ${label.toLowerCase()} config: $e',
        source: 'NotificationProviders',
        error: e,
        stackTrace: stackTrace,
      );
      Error.throwWithStackTrace(
        StateError('$label routing configuration is corrupt: $e'),
        stackTrace,
      );
    }
  }
}

/// One transport's config: the non-secret fields in the settings row, the
/// secrets in the keyring.
///
/// A missing row is a first-run default; a present but corrupt row is an
/// error rather than a silent default, which would hide the corruption and
/// could re-activate an unconfigured transport.
class TransportConfigNotifier<C extends NotificationTransportConfig>
    extends AsyncNotifier<C>
    with _SerializedAsyncWrites<C> {
  TransportConfigNotifier(this.storage);

  final TransportStorage<C> storage;

  @override
  Future<C> build() =>
      ref.watch(notificationTransportConfigsProvider).load(storage);

  Future<void> save(C config) async {
    return serializeWrite(() async {
      final loaded = state.valueOrNull;
      if (loaded == null) {
        throw StateError(
          '${storage.label} routing config is not loaded; refusing to '
          'overwrite it with the entered values.',
        );
      }
      final configs = ref.read(notificationTransportConfigsProvider);
      final saved = await configs.save(storage, config, loaded: loaded);
      state = AsyncData(saved);
      await configs.afterPublished(storage, saved);
    });
  }

  // What the imaging host shows and takes from a linked client.

  /// The config without its secrets, and which secrets are set.
  Future<HostTransportConfig> shownToClient() async {
    final C config;
    try {
      config = await future;
    } on Object catch (error) {
      return HostTransportConfig(error: '$error');
    }
    return HostTransportConfig(
      config: storage.withoutSecrets(config).toJson(),
      secretsSet: {
        for (final MapEntry(:key, :value) in storage.secretsOf(config).entries)
          if (value.isNotEmpty) key,
      },
    );
  }

  /// Saves [configJson], the config without its secrets, with [secrets]
  /// replacing the stored secrets they name. Throws [FormatException] when
  /// the config does not read.
  Future<void> saveFromClient(
    Map<String, dynamic> configJson,
    Map<String, String> secrets,
  ) async {
    final stored = storage.secretsOf(await future);
    final C next;
    try {
      next = storage
          .withSecrets(storage.withoutSecrets(storage.fromJson(configJson)), {
            for (final field in storage.secretFields)
              field: secrets[field] ?? stored[field] ?? '',
          });
    } on Object catch (error) {
      throw FormatException('$error');
    }
    await save(next);
  }
}

/// Where the notification transports' configs are kept and their tests are
/// sent: this computer's settings rows and keyring, or a linked imaging
/// host's, over its routes.
abstract interface class NotificationTransportConfigs {
  Future<C> load<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
  );

  /// Saves [config] over [loaded], the config [load] gave, and returns the
  /// config as it now reads.
  Future<C> save<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C config, {
    required C loaded,
  });

  /// Runs once the notifier shows [saved].
  Future<void> afterPublished<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C saved,
  );

  /// Sends a test message through the [kind] transport as it is saved.
  Future<NotificationResult> sendTest(NotificationTransportKind kind);

  /// Sends a test push to the phones paired with the imaging host. Throws
  /// when it could not be sent.
  Future<void> sendTestPush();
}

final notificationTransportConfigsProvider =
    hostRoleProvider<NotificationTransportConfigs>(
      here: _LocalTransportConfigs.new,
      linked: (ref, host) {
        // Another client, a script or the host itself changed one: read them
        // again.
        final changes = host.events.listen((event) {
          if (event.eventType == hostStateChangedEventType &&
              event.data['entityType'] == HostMutationEntity.settings &&
              event.data['namespace'] == notificationTransportsNamespace) {
            ref.invalidateSelf();
          }
        });
        ref.onDispose(changes.cancel);
        return _LinkedTransportConfigs(host.notifications);
      },
      name: 'notificationTransportConfigsProvider',
    );

/// The `namespace` of the host mutation a transport save publishes.
const String notificationTransportsNamespace = 'notification-transports';

/// The configs as this computer keeps them, for a test that wraps them.
NotificationTransportConfigs localNotificationTransportConfigs(Ref ref) =>
    _LocalTransportConfigs(ref);

final class _LocalTransportConfigs implements NotificationTransportConfigs {
  _LocalTransportConfigs(this._ref);

  final Ref _ref;

  @override
  Future<C> load<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
  ) async {
    // A legacy plaintext blob must have its secrets moved to the keyring
    // before the config is handed to anyone.
    if (storage.carriesLegacyCredentials) {
      await _ref.read(legacyNotificationCredentialsProvider.future);
    } else {
      await _ref.read(notificationSecretsMigrationProvider.future);
    }
    final dao = _ref.read(settingsDaoProvider);
    final secrets = _ref.read(secretsStoreProvider);
    final raw = await dao.read(storage.row);
    final base = raw == null ? storage.empty : storage.decode(raw);
    final values = <String, String>{};
    for (final field in storage.secretFields) {
      values[field] = await secrets.read(field);
    }
    return storage.withSecrets(base, values);
  }

  @override
  Future<C> save<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C config, {
    required C loaded,
  }) async {
    final dao = _ref.read(settingsDaoProvider);
    final secrets = _ref.read(secretsStoreProvider);
    await _persistConfigWithSecrets(
      dao: dao,
      secrets: secrets,
      row: storage.row,
      encodedConfig: jsonEncode(storage.withoutSecrets(config).toJson()),
      secretValues: storage.secretsOf(config),
    );
    _verifyPersistenceIdentity(dao: dao, secrets: secrets, storage: storage);
    return config;
  }

  @override
  Future<void> afterPublished<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C saved,
  ) async => storage.afterSave?.call(_ref, saved);

  /// Post-write identity guard. If the active [SettingsDao] or [SecretsStore]
  /// changed identity while the awaited persistence ran (e.g. the container
  /// was reconfigured mid-save), the value just written landed in a
  /// now-detached store and is not published as the live config. It does not
  /// roll writes back (secure storage and SQLite cannot share a transaction);
  /// [_persistConfigWithSecrets] keeps the secret-rollback semantics for the
  /// ordinary write-failure path.
  void _verifyPersistenceIdentity({
    required SettingsDao dao,
    required SecretsStore secrets,
    required TransportStorage<Object?> storage,
  }) {
    final daoChanged = _ref.scopeOver(settingsDaoProvider, dao).isStale;
    final secretsChanged = !identical(_ref.read(secretsStoreProvider), secrets);
    if (daoChanged || secretsChanged) {
      throw StateError(
        'The settings store changed while saving ${storage.identityName} '
        'routing; the entered values were not published as the live config.',
      );
    }
  }

  @override
  Future<NotificationResult> sendTest(NotificationTransportKind kind) =>
      _ref.read(notificationRouterProvider).sendTest(kind);

  @override
  Future<void> sendTestPush() =>
      _ref.read(pushNotificationServiceProvider).sendTestNotification();
}

/// The configs as [host] keeps them, for a test that stands in for the link.
NotificationTransportConfigs linkedNotificationTransportConfigs(
  HostNotifications host,
) => _LinkedTransportConfigs(host);

/// The configs of a linked host. A secret that is set reads as
/// [credentialSetMarker]; a save sends only the secrets that differ from what
/// was read, so one left as it read stays on the host as it is.
final class _LinkedTransportConfigs implements NotificationTransportConfigs {
  _LinkedTransportConfigs(this._host);

  final HostNotifications _host;
  Future<Map<NotificationTransportKind, HostTransportConfig>>? _all;

  /// One read serves every transport; a failed read is tried again.
  Future<Map<NotificationTransportKind, HostTransportConfig>> _read() =>
      _all ??= _host.getNotificationTransports().catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        _all = null;
        Error.throwWithStackTrace(error, stackTrace);
      });

  C _shown<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    HostTransportConfig entry,
  ) {
    if (entry.error case final error?) throw StateError(error);
    return storage.withHiddenSecrets(
      storage.fromJson(entry.config),
      entry.secretsSet,
    );
  }

  @override
  Future<C> load<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
  ) async {
    final entry = (await _read())[storage.kind];
    return entry == null ? storage.empty : _shown(storage, entry);
  }

  @override
  Future<C> save<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C config, {
    required C loaded,
  }) async {
    final before = storage.secretsOf(loaded);
    final saved = await _host.updateNotificationTransport(
      storage.kind,
      config: storage.withoutSecrets(config).toJson(),
      secrets: {
        for (final MapEntry(:key, :value) in storage.secretsOf(config).entries)
          if (before[key] != value) key: value,
      },
    );
    return _shown(storage, saved);
  }

  /// The host ran its own afterwards when it saved.
  @override
  Future<void> afterPublished<C extends NotificationTransportConfig>(
    TransportStorage<C> storage,
    C saved,
  ) async {}

  @override
  Future<NotificationResult> sendTest(NotificationTransportKind kind) =>
      _host.testNotificationTransport(kind);

  @override
  Future<void> sendTestPush() async {
    final result = await _host.sendTestPush();
    if (!result.success) {
      throw StateError(result.error ?? 'The test push was not sent.');
    }
  }
}

String _hidden(Set<String> set, String field) =>
    set.contains(field) ? credentialSetMarker : '';

Map<String, String> _decodeWebhookHeaders(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('webhook headers must be an object');
    }
    final headers = <String, String>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException(
          'webhook header names and values must be strings',
        );
      }
      headers[entry.key as String] = entry.value as String;
    }
    return headers;
  } catch (error, stackTrace) {
    Error.throwWithStackTrace(
      StateError('Webhook routing credentials are corrupt: $error'),
      stackTrace,
    );
  }
}

final _emailStorage = TransportStorage<EmailTransportConfig>(
  kind: NotificationTransportKind.email,
  label: 'Email',
  identityName: 'email',
  empty: const EmailTransportConfig(),
  fromJson: EmailTransportConfig.fromJson,
  secretFields: const [SecretField.emailPassword],
  withoutSecrets: (c) => c.copyWith(password: ''),
  secretsOf: (c) => {SecretField.emailPassword: c.password},
  withSecrets: (base, s) =>
      base.copyWith(password: s[SecretField.emailPassword]),
  withHiddenSecrets: (base, set) =>
      base.copyWith(password: _hidden(set, SecretField.emailPassword)),
);

/// The URL and headers are stitched back through `fromJson`, so a malformed
/// URL in the keyring counts as corruption like a malformed stored field.
final _webhookStorage = TransportStorage<WebhookTransportConfig>(
  kind: NotificationTransportKind.webhookGeneric,
  label: 'Webhook',
  identityName: 'webhook',
  empty: const WebhookTransportConfig(),
  fromJson: WebhookTransportConfig.fromJson,
  secretFields: const [
    SecretField.genericWebhookUrl,
    SecretField.genericWebhookHeaders,
  ],
  withoutSecrets: (c) => c.copyWith(url: '', headers: const {}),
  secretsOf: (c) => {
    SecretField.genericWebhookUrl: c.url,
    SecretField.genericWebhookHeaders: c.headers.isEmpty
        ? ''
        : jsonEncode(c.headers),
  },
  withSecrets: (base, s) {
    final encodedHeaders = s[SecretField.genericWebhookHeaders]!;
    final headers = encodedHeaders.isEmpty
        ? const <String, String>{}
        : _decodeWebhookHeaders(encodedHeaders);
    return WebhookTransportConfig.fromJson({
      ...base.toJson(),
      'url': s[SecretField.genericWebhookUrl],
      'headers': headers,
    });
  },
  withHiddenSecrets: (base, set) => base.copyWith(
    url: _hidden(set, SecretField.genericWebhookUrl),
    headers: set.contains(SecretField.genericWebhookHeaders)
        ? const {credentialSetMarker: credentialSetMarker}
        : const {},
  ),
);

final _pushoverStorage = TransportStorage<PushoverTransportConfig>(
  kind: NotificationTransportKind.pushover,
  label: 'Pushover',
  identityName: 'Pushover',
  empty: const PushoverTransportConfig(),
  fromJson: PushoverTransportConfig.fromJson,
  secretFields: const [
    SecretField.pushoverApiToken,
    SecretField.pushoverUserKey,
  ],
  withoutSecrets: (c) => c.copyWith(apiToken: '', userKey: ''),
  secretsOf: (c) => {
    SecretField.pushoverApiToken: c.apiToken,
    SecretField.pushoverUserKey: c.userKey,
  },
  withSecrets: (base, s) => base.copyWith(
    apiToken: s[SecretField.pushoverApiToken],
    userKey: s[SecretField.pushoverUserKey],
  ),
  withHiddenSecrets: (base, set) => base.copyWith(
    apiToken: _hidden(set, SecretField.pushoverApiToken),
    userKey: _hidden(set, SecretField.pushoverUserKey),
  ),
  carriesLegacyCredentials: true,
  afterSave: (ref, config) async {
    final legacy = ref.read(appSettingsProvider).valueOrNull;
    if (legacy == null) return;
    final settings = ref.read(appSettingsProvider.notifier);
    await _mirrorToAppSettings([
      (
        current: legacy.pushoverKey,
        value: config.apiToken,
        set: settings.setPushoverKey,
      ),
      (
        current: legacy.pushoverUser,
        value: config.userKey,
        set: settings.setPushoverUser,
      ),
    ]);
  },
);

final _telegramStorage = TransportStorage<TelegramTransportConfig>(
  kind: NotificationTransportKind.telegram,
  label: 'Telegram',
  identityName: 'Telegram',
  empty: const TelegramTransportConfig(),
  fromJson: TelegramTransportConfig.fromJson,
  secretFields: const [SecretField.telegramBotToken],
  withoutSecrets: (c) => c.copyWith(botToken: ''),
  secretsOf: (c) => {SecretField.telegramBotToken: c.botToken},
  withSecrets: (base, s) =>
      base.copyWith(botToken: s[SecretField.telegramBotToken]),
  withHiddenSecrets: (base, set) =>
      base.copyWith(botToken: _hidden(set, SecretField.telegramBotToken)),
);

final _discordStorage = TransportStorage<DiscordTransportConfig>(
  kind: NotificationTransportKind.discord,
  label: 'Discord',
  identityName: 'Discord',
  empty: const DiscordTransportConfig(),
  fromJson: DiscordTransportConfig.fromJson,
  secretFields: const [SecretField.discordWebhookUrl],
  withoutSecrets: (c) => c.copyWith(webhookUrl: ''),
  secretsOf: (c) => {SecretField.discordWebhookUrl: c.webhookUrl},
  withSecrets: (base, s) => DiscordTransportConfig.fromJson({
    ...base.toJson(),
    'webhookUrl': s[SecretField.discordWebhookUrl],
  }),
  withHiddenSecrets: (base, set) =>
      base.copyWith(webhookUrl: _hidden(set, SecretField.discordWebhookUrl)),
  carriesLegacyCredentials: true,
  afterSave: (ref, config) async {
    final legacy = ref.read(appSettingsProvider).valueOrNull;
    if (legacy == null) return;
    await _mirrorToAppSettings([
      (
        current: legacy.discordWebhook,
        value: config.webhookUrl,
        set: ref.read(appSettingsProvider.notifier).setDiscordWebhook,
      ),
    ]);
  },
);

final _mqttStorage = TransportStorage<MqttTransportConfig>(
  kind: NotificationTransportKind.mqtt,
  label: 'MQTT',
  identityName: 'MQTT',
  empty: const MqttTransportConfig(),
  fromJson: MqttTransportConfig.fromJson,
  secretFields: const [SecretField.mqttPassword],
  withoutSecrets: (c) => c.copyWith(clearPassword: true),
  secretsOf: (c) => {SecretField.mqttPassword: c.password ?? ''},
  withSecrets: (base, s) {
    final password = s[SecretField.mqttPassword]!;
    return base.copyWith(password: password.isEmpty ? null : password);
  },
  withHiddenSecrets: (base, set) => set.contains(SecretField.mqttPassword)
      ? base.copyWith(password: credentialSetMarker)
      : base.copyWith(clearPassword: true),
);

class EmailConfigNotifier
    extends TransportConfigNotifier<EmailTransportConfig> {
  EmailConfigNotifier() : super(_emailStorage);
}

class WebhookConfigNotifier
    extends TransportConfigNotifier<WebhookTransportConfig> {
  WebhookConfigNotifier() : super(_webhookStorage);
}

class PushoverConfigNotifier
    extends TransportConfigNotifier<PushoverTransportConfig> {
  PushoverConfigNotifier() : super(_pushoverStorage);
}

class TelegramConfigNotifier
    extends TransportConfigNotifier<TelegramTransportConfig> {
  TelegramConfigNotifier() : super(_telegramStorage);
}

class DiscordConfigNotifier
    extends TransportConfigNotifier<DiscordTransportConfig> {
  DiscordConfigNotifier() : super(_discordStorage);
}

class MqttConfigNotifier extends TransportConfigNotifier<MqttTransportConfig> {
  MqttConfigNotifier() : super(_mqttStorage);
}

class RoutingMatrixNotifier extends AsyncNotifier<NotificationRoutingMatrix>
    with _SerializedAsyncWrites<NotificationRoutingMatrix> {
  @override
  Future<NotificationRoutingMatrix> build() async {
    // Watched: a linked client or a script that writes the row over the API
    // changes the routing the host sends with.
    final dao = ref.watch(settingsDaoProvider);
    await ref.read(legacyNotificationCredentialsProvider.future);
    final raw = await dao.read(StoreSettings.notificationRouting);
    if (raw == null) return NotificationRoutingMatrix.defaults();
    try {
      return NotificationRoutingMatrix.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (e, stackTrace) {
      Log.error(
        '[NotificationProviders] Bad routing matrix: $e',
        source: 'NotificationProviders',
        error: e,
        stackTrace: stackTrace,
      );
      Error.throwWithStackTrace(
        StateError('Notification routing matrix is corrupt: $e'),
        stackTrace,
      );
    }
  }

  Future<void> save(NotificationRoutingMatrix matrix) async {
    return serializeWrite(() => _persist(matrix));
  }

  Future<void> _persist(NotificationRoutingMatrix matrix) async {
    final dao = ref.read(settingsDaoProvider);
    await dao.write(
      StoreSettings.notificationRouting,
      jsonEncode(matrix.toJson()),
    );
    if (ref.scopeOver(settingsDaoProvider, dao).isStale) {
      throw StateError(
        'The settings database changed while saving notification routing.',
      );
    }
    state = AsyncData(matrix);
  }

  Future<void> setEnabled(bool enabled) async {
    return serializeWrite(() async {
      final current = state.valueOrNull;
      if (current == null) {
        throw StateError(
          'Notification routing is not loaded; refusing to overwrite it '
          'with defaults.',
        );
      }
      await _persist(current.copyWith(enabled: enabled));
    });
  }

  Future<void> setRule(
    NotificationCategory category,
    NotificationRoutingRule rule,
  ) async {
    return serializeWrite(() async {
      final current = state.valueOrNull;
      if (current == null) {
        throw StateError(
          'Notification routing is not loaded; refusing to overwrite it '
          'with defaults.',
        );
      }
      await _persist(current.withRule(category, rule));
    });
  }
}

final emailTransportConfigProvider =
    AsyncNotifierProvider<EmailConfigNotifier, EmailTransportConfig>(
      EmailConfigNotifier.new,
    );

final webhookTransportConfigProvider =
    AsyncNotifierProvider<WebhookConfigNotifier, WebhookTransportConfig>(
      WebhookConfigNotifier.new,
    );

final pushoverTransportConfigProvider =
    AsyncNotifierProvider<PushoverConfigNotifier, PushoverTransportConfig>(
      PushoverConfigNotifier.new,
    );

final telegramTransportConfigProvider =
    AsyncNotifierProvider<TelegramConfigNotifier, TelegramTransportConfig>(
      TelegramConfigNotifier.new,
    );

final discordTransportConfigProvider =
    AsyncNotifierProvider<DiscordConfigNotifier, DiscordTransportConfig>(
      DiscordConfigNotifier.new,
    );

final mqttTransportConfigProvider =
    AsyncNotifierProvider<MqttConfigNotifier, MqttTransportConfig>(
      MqttConfigNotifier.new,
    );

final notificationRoutingMatrixProvider =
    AsyncNotifierProvider<RoutingMatrixNotifier, NotificationRoutingMatrix>(
      RoutingMatrixNotifier.new,
    );

/// The NotificationRouter singleton.
///
/// Rebuilds when the backend changes (so it re-attaches to the new
/// event stream). Config changes from individual transport providers
/// are forwarded in-place via `updateConfig` to avoid tearing the
/// router down for every setting toggle.
final notificationRouterProvider = Provider<NotificationRouter>((ref) {
  final backend = ref.watch(diagnosticsBackendProvider);
  final uiNotifier = ref.read(uiNotificationProvider.notifier);

  // Routing credentials and delivery are host-owned. A linked client mirrors
  // the host event stream into a controller device; running that stream
  // through configs from the controller's local database would make external
  // delivery depend on the phone being connected and can duplicate the host's
  // own sends. Remote controllers retain only local in-app banners until the
  // host exposes routing configuration APIs.
  if (ref.watch(isRemoteModeProvider)) {
    final router = NotificationRouter(
      transports: [
        InAppTransport(
          uiNotifier,
          currentScreen: () => ref.read(currentScreenProvider),
        ),
      ],
      matrix: NotificationRoutingMatrix.inAppOnly(),
    );
    router.attachEventStream(backend.eventStream);
    ref.onDispose(() => unawaited(router.dispose()));
    return router;
  }

  final pushService = ref.read(pushNotificationServiceProvider);

  // Resolve initial configs synchronously (each provider returns its
  // default value before the DB read completes). The router applies the
  // real persisted values via the listeners registered below as soon as
  // they arrive.
  final emailCfg =
      ref.read(emailTransportConfigProvider).valueOrNull ??
      const EmailTransportConfig();
  final webhookCfg =
      ref.read(webhookTransportConfigProvider).valueOrNull ??
      const WebhookTransportConfig();
  final pushoverCfg =
      ref.read(pushoverTransportConfigProvider).valueOrNull ??
      const PushoverTransportConfig();
  final telegramCfg =
      ref.read(telegramTransportConfigProvider).valueOrNull ??
      const TelegramTransportConfig();
  final discordCfg =
      ref.read(discordTransportConfigProvider).valueOrNull ??
      const DiscordTransportConfig();
  final mqttCfg =
      ref.read(mqttTransportConfigProvider).valueOrNull ??
      const MqttTransportConfig();

  final inApp = InAppTransport(
    uiNotifier,
    currentScreen: () => ref.read(currentScreenProvider),
  );
  final systemPush = SystemPushTransport(pushService);
  final email = EmailTransport(config: emailCfg);
  final webhook = WebhookTransport(config: webhookCfg);
  final pushover = PushoverTransport(config: pushoverCfg);
  final telegram = TelegramTransport(config: telegramCfg);
  final discord = DiscordTransport(config: discordCfg);
  final mqtt = MqttTransport(config: mqttCfg);

  final transports = <NotificationTransport>[
    inApp,
    systemPush,
    email,
    webhook,
    pushover,
    telegram,
    discord,
    mqtt,
  ];

  // While the stored matrix is loading or unreadable the router still shows
  // notices in-app but sends nothing anywhere else: no routing the operator
  // never saw may page a phone or post to a webhook.
  final matrix =
      ref.read(notificationRoutingMatrixProvider).valueOrNull ??
      NotificationRoutingMatrix.inAppOnly();
  final router = NotificationRouter(transports: transports, matrix: matrix);
  router.attachEventStream(backend.eventStream);

  // Listen for transport-config changes and forward in-place. On provider
  // error (corrupt/unavailable config) each external transport is reset to its
  // unconfigured safe config so stale credentials can no longer send; only
  // authoritative data re-activates it.
  ref.listen(emailTransportConfigProvider, (prev, next) {
    _applyOrReset(next, email.updateConfig, const EmailTransportConfig());
  });
  ref.listen(webhookTransportConfigProvider, (prev, next) {
    _applyOrReset(next, webhook.updateConfig, const WebhookTransportConfig());
  });
  ref.listen(pushoverTransportConfigProvider, (prev, next) {
    _applyOrReset(next, pushover.updateConfig, const PushoverTransportConfig());
  });
  ref.listen(telegramTransportConfigProvider, (prev, next) {
    _applyOrReset(next, telegram.updateConfig, const TelegramTransportConfig());
  });
  ref.listen(discordTransportConfigProvider, (prev, next) {
    _applyOrReset(next, discord.updateConfig, const DiscordTransportConfig());
  });
  ref.listen(mqttTransportConfigProvider, (prev, next) {
    _applyOrReset(next, mqtt.updateConfig, const MqttTransportConfig());
  });
  ref.listen(notificationRoutingMatrixProvider, (prev, next) {
    // A matrix that becomes unreadable can no longer send anywhere but in-app.
    if (next.hasError) {
      router.updateMatrix(NotificationRoutingMatrix.inAppOnly());
      return;
    }
    next.whenData(router.updateMatrix);
  });

  // A linked client has no access to this host's keyring; it edits Discord
  // and Pushover through the three app settings that sync here. Whatever it
  // changes becomes the transport config.
  ref.listen(appSettingsProvider, (prev, next) {
    // On a linked client these settings mirror the host's, as markers when
    // the link has no admin access; they are not this computer's credentials.
    // This listener belongs to the local-mode router and can fire once more
    // while the switch to a link rebuilds it, when this provider may no
    // longer read through `ref`; ask the container for the current mode.
    if (ref.container.read(isRemoteModeProvider)) return;
    final before = prev?.valueOrNull;
    final after = next.valueOrNull;
    if (before == null || after == null) return;
    if (before.discordWebhook != after.discordWebhook) {
      final webhook = after.discordWebhook.trim();
      final cfg = ref.read(discordTransportConfigProvider).valueOrNull;
      if (cfg != null && cfg.webhookUrl != webhook) {
        _saveFromAppSettings(
          ref
              .read(discordTransportConfigProvider.notifier)
              .save(cfg.copyWith(webhookUrl: webhook)),
        );
      }
    }
    if (before.pushoverKey != after.pushoverKey ||
        before.pushoverUser != after.pushoverUser) {
      final token = after.pushoverKey.trim();
      final user = after.pushoverUser.trim();
      final cfg = ref.read(pushoverTransportConfigProvider).valueOrNull;
      if (cfg != null && (cfg.apiToken != token || cfg.userKey != user)) {
        _saveFromAppSettings(
          ref
              .read(pushoverTransportConfigProvider.notifier)
              .save(cfg.copyWith(apiToken: token, userKey: user)),
        );
      }
    }
  });

  ref.onDispose(() {
    // Don't await — provider disposal is synchronous.
    unawaited(router.dispose());
  });

  return router;
});

void _saveFromAppSettings(Future<void> save) {
  unawaited(
    save.catchError((Object e) {
      Log.error(
        '[NotificationProviders] Could not apply a credential edited from a '
        'linked client: $e',
        source: 'NotificationProviders',
      );
    }),
  );
}

/// Sends one test message through a transport built from credentials that
/// are not the stored config (what a linked client has typed, before the host
/// has them), then disposes it.
final notificationTransportProbeProvider =
    Provider<Future<NotificationResult> Function(NotificationTransport)>((ref) {
      return (transport) async {
        try {
          return await transport.send(
            NotificationMessage(
              category: NotificationCategory.custom,
              title: 'Skotiq test',
              body: 'This is a test notification from Skotiq.',
            ),
          );
        } finally {
          await transport.dispose();
        }
      };
    });

/// Transport kinds that currently hold enough configuration to actually
/// deliver.
///
/// [NotificationRouter] drops any transport whose `isConfigured` is false when
/// a notification fires, so a routing rule naming an unconfigured transport
/// delivers nothing and logs nothing. The routing UI reads this so it cannot
/// promise the operator a channel that would never reach them.
final configuredNotificationTransportsProvider =
    Provider<Set<NotificationTransportKind>>((ref) {
      final configured = <NotificationTransportKind>{
        // Holds no credentials: InAppTransport.isConfigured is always true.
        NotificationTransportKind.inApp,
      };
      void addIf(NotificationTransportKind kind, bool ready) {
        if (ready) configured.add(kind);
      }

      addIf(
        NotificationTransportKind.systemPush,
        // SystemPushTransport.isConfigured mirrors the push master gate.
        ref.watch(pushNotificationConfigProvider).valueOrNull?.enabled ?? false,
      );
      addIf(
        NotificationTransportKind.email,
        ref.watch(emailTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      addIf(
        NotificationTransportKind.webhookGeneric,
        ref.watch(webhookTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      addIf(
        NotificationTransportKind.pushover,
        ref.watch(pushoverTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      addIf(
        NotificationTransportKind.telegram,
        ref.watch(telegramTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      addIf(
        NotificationTransportKind.discord,
        ref.watch(discordTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      addIf(
        NotificationTransportKind.mqtt,
        ref.watch(mqttTransportConfigProvider).valueOrNull?.isConfigured ??
            false,
      );
      return configured;
    });

/// Apply an authoritative transport config to [update], or reset the transport
/// to its unconfigured [safe] config when the provider errors. Loading states
/// with no value leave the transport untouched (the router was seeded with the
/// safe default, and a mid-flight reload keeps the last authoritative config
/// until it resolves).
void _applyOrReset<T>(AsyncValue<T> next, void Function(T) update, T safe) {
  if (next.hasError) {
    update(safe);
    return;
  }
  final value = next.valueOrNull;
  if (value != null) update(value);
}
