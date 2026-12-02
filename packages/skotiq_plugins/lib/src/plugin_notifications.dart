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

/// The [PluginNotificationHook] a plugin uses when the app supplies none (the
/// package alone, a test): it posts to the services itself.
class HttpPluginNotificationHook implements PluginNotificationHook {
  HttpPluginNotificationHook({http.Client Function()? clientBuilder})
    : _clientBuilder = clientBuilder ?? http.Client.new;

  final http.Client Function() _clientBuilder;

  @override
  Future<PluginNotificationResult> sendPushover(
    PluginPushoverMessage message,
  ) async {
    final client = _clientBuilder();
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
      final response = await client
          .post(
            Uri.parse('https://api.pushover.net/1/messages.json'),
            body: body,
          )
          .timeout(pluginHttpTimeout);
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
    } finally {
      client.close();
    }
  }

  @override
  Future<PluginNotificationResult> sendDiscord(
    Uri webhook,
    Map<String, dynamic> payload,
  ) async {
    final client = _clientBuilder();
    try {
      final response = await client
          .post(
            webhook,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(pluginHttpTimeout);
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
    } finally {
      client.close();
    }
  }
}
