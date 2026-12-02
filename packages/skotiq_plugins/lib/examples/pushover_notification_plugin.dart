// Pushover Notification plugin — adds a sequence node that posts a
// Pushover push notification when executed.
//
// This is a "per-node" Pushover transport, distinct from the built-in
// app-wide Pushover transport. Use this when:
// * you want a notification only for ONE specific sequence step (e.g.
//   "ping me when the meridian flip is done") without enabling Pushover
//   as a global transport, or
// * you want a customized title / priority / device that differs from
//   the global default.
//
// Configuration parameters (read from the node config map):
// * `title` (String, required): notification title.
// * `message` (String, required): notification body.
// * `priority` (int, optional, default 0): Pushover priority -2..2.
// * `device` (String, optional): target Pushover device (`""` => all).
//
// Credentials are the app's Pushover notification settings (its Pushover
// transport), read through a [PushoverCredentialStore], so they are entered
// once and never embedded in saved sequences.
import 'dart:async';

import 'package:http/http.dart' as http;

import '../src/plugin_api.dart';
import '../src/plugin_notifications.dart';

/// A Pushover application token and user/group key.
typedef PushoverCredentials = ({String apiToken, String userKey});

/// Where the plugin reads its credentials: the app's Pushover notification
/// settings.
abstract interface class PushoverCredentialStore {
  /// The credentials, or null when either is not set.
  Future<PushoverCredentials?> read();

  /// Takes [credentials] the plugin kept itself when the app has none set.
  /// True when the app's settings now hold the credentials the plugin uses,
  /// whether these or ones already set; false when it cannot answer here (a
  /// linked client, whose host keeps them).
  Future<bool> adopt(PushoverCredentials credentials);
}

/// Rows of the plugin's own storage that held its credentials before they
/// moved to the app's Pushover notification settings.
const String _storedApiTokenKey = 'pushover.apiToken';
const String _storedUserKeyKey = 'pushover.userKey';

/// Plugin entry point. Exposes a single `pushover.notify` sequence node.
class PushoverNotificationPlugin extends SequencePlugin {
  /// Where the node sends: the app's notification senders, else
  /// [HttpPluginNotificationHook] posting with [clientBuilder]'s client.
  final PluginNotificationHook notifications;

  /// Null: the plugin has no credentials (the package alone, a test).
  final PushoverCredentialStore? credentials;

  PushoverNotificationPlugin({
    http.Client Function()? clientBuilder,
    PluginNotificationHook? notifications,
    this.credentials,
  }) : notifications =
           notifications ??
           HttpPluginNotificationHook(clientBuilder: clientBuilder);

  @override
  String get id => 'com.skotiq.examples.pushover';

  @override
  String get name => 'Pushover Notification';

  @override
  String get version => '1.0.0';

  @override
  String get description =>
      'Adds a sequence node that sends a Pushover push notification with a '
      'configurable title, message, and priority. It sends with the Pushover '
      'credentials of the notification settings, so they do not leak into '
      'saved sequences.';

  @override
  String get author => 'Skotiq Team';

  @override
  String? get minAppVersion => '2.5.0';

  @override
  Future<void> onLoad(PluginContext context) async {
    try {
      await _moveStoredCredentials(context);
    } catch (e) {
      // Kept in plugin storage; the next load tries again.
      context.logger.error(
        'Could not move the Pushover credentials to the notification '
        'settings: $e',
      );
    }
  }

  /// Credentials the plugin kept in its own storage move to the app's
  /// Pushover settings once, unless those already hold some, and leave the
  /// plugin's storage.
  Future<void> _moveStoredCredentials(PluginContext context) async {
    final store = credentials;
    if (store == null) return;
    final apiToken = _nonEmpty(
      await context.storage.getString(_storedApiTokenKey),
    );
    final userKey = _nonEmpty(
      await context.storage.getString(_storedUserKeyKey),
    );
    if (apiToken == null && userKey == null) return;
    final String outcome;
    if (apiToken == null || userKey == null) {
      outcome =
          'Dropped a Pushover token or user key without its pair from '
          'plugin storage';
    } else {
      final stored = await store.read();
      if (!await store.adopt((apiToken: apiToken, userKey: userKey))) return;
      outcome = stored == null
          ? 'Pushover credentials moved from plugin storage to the Pushover '
                'notification settings'
          : 'Dropped the Pushover credentials in plugin storage: the Pushover '
                'notification settings hold their own';
    }
    await context.storage.remove(_storedApiTokenKey);
    await context.storage.remove(_storedUserKeyKey);
    context.logger.info(outcome);
  }

  static String? _nonEmpty(String? stored) {
    final value = stored?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  @override
  Future<void> onUnload() async {}

  @override
  List<SequenceNodeDefinition> get nodeDefinitions => [
    SequenceNodeDefinition(
      id: 'pushover.notify',
      name: 'Pushover Notification',
      category: 'Notifications',
      description:
          'Send a Pushover push notification. Title and message are '
          'configured per-node; the credentials are the Pushover ones of '
          'the notification settings.',
      createNode: (params) {
        final title = (params['title'] as String? ?? '').trim();
        final message = (params['message'] as String? ?? '').trim();
        final priority = (params['priority'] as num?)?.toInt() ?? 0;
        final device = (params['device'] as String?)?.trim();
        return _PushoverNotificationNode(
          title: title,
          message: message,
          priority: priority,
          device: (device == null || device.isEmpty) ? null : device,
          notifications: notifications,
          credentials: credentials,
        );
      },
    ),
  ];
}

class _PushoverNotificationNode implements PluginSequenceNode {
  final String title;
  final String message;
  final int priority;
  final String? device;
  final PluginNotificationHook notifications;
  final PushoverCredentialStore? credentials;

  _PushoverNotificationNode({
    required this.title,
    required this.message,
    required this.priority,
    required this.device,
    required this.notifications,
    required this.credentials,
  });

  @override
  String? validate() {
    if (title.isEmpty) return 'Pushover title is required';
    if (message.isEmpty) return 'Pushover message is required';
    if (priority < -2 || priority > 2) {
      return 'Pushover priority must be in [-2, 2]; got $priority';
    }
    return null;
  }

  @override
  Future<bool> execute(PluginContext context) async {
    final PushoverCredentials? stored;
    try {
      stored = await credentials?.read();
    } catch (e) {
      context.logger.error(
        'Could not read the Pushover credentials of the notification '
        'settings: $e; skipping push',
      );
      return false;
    }
    if (stored == null) {
      context.logger.error(
        'Pushover is not set up: add the API token and user key under '
        'Settings > Notifications > Pushover; skipping push',
      );
      return false;
    }
    final (:apiToken, :userKey) = stored;

    context.logger.info(
      'Sending Pushover notification: priority=$priority, '
      'device=${device ?? "(any)"}',
    );
    final result = await notifications.sendPushover(
      PluginPushoverMessage(
        apiToken: apiToken,
        userKey: userKey,
        title: title,
        message: message,
        priority: priority,
        device: device,
      ),
    );
    final error = result.error;
    if (error != null) {
      context.logger.error(error, result.cause, result.stackTrace);
      return false;
    }
    context.eventBus.emit('plugin.pushover.sent', {
      'title': title,
      'priority': priority,
      'request_id': result.requestId,
    });
    return true;
  }
}
