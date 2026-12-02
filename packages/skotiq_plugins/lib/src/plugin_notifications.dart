import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'plugin_http.dart';

/// One Pushover message a plugin node sends, with the credentials it read.
class PluginPushoverMessage {
  const PluginPushoverMessage({
    required this.apiToken,
    required this.userKey,
    required this.title,
    required this.message,
    required this.priority,
    this.device,
  });

  final String apiToken;
  final String userKey;
  final String title;
  final String message;

  /// Pushover's -2..2 priority, sent as given.
  final int priority;

  /// The Pushover device to reach; null reaches all of the user's devices.
  final String? device;
}

/// How a send went. [error] is the text the node logs when it failed, with
/// the [cause] and [stackTrace] of an exception when one was thrown.
class PluginNotificationResult {
  const PluginNotificationResult.sent({this.requestId})
    : error = null,
      cause = null,
      stackTrace = null;

  const PluginNotificationResult.failed(
    String this.error, {
    this.cause,
    this.stackTrace,
  }) : requestId = null;

  final String? error;
  final Object? cause;
  final StackTrace? stackTrace;

  /// The service's id for the message (Pushover's `request`), when it gives
  /// one.
  final Object? requestId;

  bool get ok => error == null;
}

/// Where the bundled notification plugins send: the app supplies its own
/// notification senders, so a plugin node and the app's alert of the same
/// service go out through one sender. Each message is sent exactly as the
/// node built it.
abstract interface class PluginNotificationHook {
  Future<PluginNotificationResult> sendPushover(PluginPushoverMessage message);

  /// Posts [payload] (a Discord webhook body) to [webhook].
  Future<PluginNotificationResult> sendDiscord(
    Uri webhook,
    Map<String, dynamic> payload,
  );
}

/// Sends a Pushover form (token, user, title, message, priority, device) and
/// answers with Pushover's response.
typedef PluginPushoverPost =
    Future<http.Response> Function(Map<String, String> form);

/// Posts a Discord webhook body to a webhook and answers with Discord's
/// response.
typedef PluginDiscordPost =
    Future<http.Response> Function(Uri webhook, Map<String, dynamic> payload);

/// The one reading of what Pushover and Discord answer a plugin's message.
/// The POST itself is the app's sender ([HttpPluginNotificationHook.through])
/// or, when the app supplies none (the package alone, a test), a client of
/// the plugin's own.
class HttpPluginNotificationHook implements PluginNotificationHook {
  HttpPluginNotificationHook({http.Client Function()? clientBuilder})
    : this.through(
        postPushover: (form) => _withClient(
          clientBuilder,
          (client) => client.post(
            Uri.parse('https://api.pushover.net/1/messages.json'),
            body: form,
          ),
        ),
        postDiscord: (webhook, payload) => _withClient(
          clientBuilder,
          (client) => client.post(
            webhook,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          ),
        ),
      );

  HttpPluginNotificationHook.through({
    required PluginPushoverPost postPushover,
    required PluginDiscordPost postDiscord,
  }) : _postPushover = postPushover,
       _postDiscord = postDiscord;

  final PluginPushoverPost _postPushover;
  final PluginDiscordPost _postDiscord;

  static Future<http.Response> _withClient(
    http.Client Function()? clientBuilder,
    Future<http.Response> Function(http.Client client) post,
  ) async {
    final client = (clientBuilder ?? http.Client.new)();
    try {
      return await post(client).timeout(pluginHttpTimeout);
    } finally {
      client.close();
    }
  }

  @override
  Future<PluginNotificationResult> sendPushover(
    PluginPushoverMessage message,
  ) async {
    try {
      final body = <String, String>{
        'token': message.apiToken,
        'user': message.userKey,
        'title': message.title,
        'message': message.message,
        'priority': '${message.priority}',
      };
      final device = message.device;
      if (device != null) body['device'] = device;
      final response = await _postPushover(body);
      if (response.statusCode != 200) {
        return PluginNotificationResult.failed(
          'Pushover responded ${response.statusCode}: ${response.body}',
        );
      }
      // Pushover returns { status: 1, request: "..." } on success and
      // { status: 0, errors: [ ... ] } on failure.
      try {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        if (decoded['status'] != 1) {
          return PluginNotificationResult.failed(
            'Pushover refused: ${decoded['errors'] ?? decoded}',
          );
        }
        return PluginNotificationResult.sent(requestId: decoded['request']);
      } on FormatException catch (e) {
        return PluginNotificationResult.failed(
          'Pushover returned non-JSON body: ${response.body}',
          cause: e,
        );
      }
    } catch (e, stackTrace) {
      return PluginNotificationResult.failed(
        'Pushover POST threw',
        cause: e,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<PluginNotificationResult> sendDiscord(
    Uri webhook,
    Map<String, dynamic> payload,
  ) async {
    try {
      final response = await _postDiscord(webhook, payload);
      // Discord responds 204 No Content on success.
      if (response.statusCode == 204 || response.statusCode == 200) {
        return const PluginNotificationResult.sent();
      }
      return PluginNotificationResult.failed(
        'Discord webhook returned ${response.statusCode}: ${response.body}',
      );
    } catch (e, stackTrace) {
      return PluginNotificationResult.failed(
        'Discord webhook POST threw',
        cause: e,
        stackTrace: stackTrace,
      );
    }
  }
}
