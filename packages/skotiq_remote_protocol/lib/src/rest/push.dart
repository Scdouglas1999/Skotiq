/// Bodies of the `/api/push/*` routes (`PushApi`).
library;

import '../push/device_push_preferences.dart';
import '../wire/json_fields.dart';
import '../wire/wire_enum.dart';
import 'request_body.dart';

/// The cloud service a phone's push token belongs to. The words are also the
/// `platform` column of the host's `device_push_tokens` table.
enum PushPlatform {
  /// Firebase Cloud Messaging: Android.
  fcm,

  /// Apple Push Notification service: iOS.
  apns;

  String get wire => name;

  static PushPlatform? fromWire(String? raw) =>
      enumFromWire(PushPlatform.values, raw);
}

/// `POST /api/push/register-token`: the phone hands the host the token its
/// push service issued, for the device id it paired as. The host reads the
/// fields through [PushTokenRegistration.fromBody] (length limits, a 400 per
/// field).
class PushTokenRegistration {
  const PushTokenRegistration({
    required this.deviceId,
    required this.platform,
    required this.token,
  });

  final String deviceId;
  final PushPlatform platform;
  final String token;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'platform': platform.wire,
    'token': token,
  };

  factory PushTokenRegistration.fromBody(RequestBody body) {
    final deviceId = body.requireString('deviceId', maxLength: 128);
    final platformWord = body.requireString('platform', maxLength: 16);
    final token = body.requireString('token', maxLength: 4096);
    final platform = PushPlatform.fromWire(platformWord);
    if (platform == null) {
      final words = PushPlatform.values.map((p) => p.wire);
      throw BadRequestError(
        field: 'platform',
        expected: words.map((w) => "'$w'").join(' | '),
        message: 'platform must be one of: ${words.join(', ')}',
      );
    }
    return PushTokenRegistration(
      deviceId: deviceId,
      platform: platform,
      token: token,
    );
  }
}

/// One device's cellular push preferences: the `GET /api/push/preferences`
/// answer, the `PUT /api/push/preferences` body and its answer. The host
/// reads the PUT body with its request validation; an omitted switch is its
/// [DevicePushPreferences] default.
class DevicePushPreferencesBody {
  const DevicePushPreferencesBody({
    required this.deviceId,
    required this.preferences,
  });

  final String deviceId;
  final DevicePushPreferences preferences;

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'enabled': preferences.enabled,
    'muteSequenceFailed': preferences.muteSequenceFailed,
    'muteWeatherUnsafe': preferences.muteWeatherUnsafe,
    'muteGuidingLost': preferences.muteGuidingLost,
    'muteAutofocusFailed': preferences.muteAutofocusFailed,
    'muteEquipmentDisconnected': preferences.muteEquipmentDisconnected,
  };

  factory DevicePushPreferencesBody.fromJson(Map<String, dynamic> json) {
    const row = 'push preferences';
    return DevicePushPreferencesBody(
      deviceId: requiredString(json, 'deviceId', row),
      preferences: DevicePushPreferences(
        enabled: requiredBool(json, 'enabled', row),
        muteSequenceFailed: requiredBool(json, 'muteSequenceFailed', row),
        muteWeatherUnsafe: requiredBool(json, 'muteWeatherUnsafe', row),
        muteGuidingLost: requiredBool(json, 'muteGuidingLost', row),
        muteAutofocusFailed: requiredBool(json, 'muteAutofocusFailed', row),
        muteEquipmentDisconnected: requiredBool(
          json,
          'muteEquipmentDisconnected',
          row,
        ),
      ),
    );
  }
}

/// `PushApi.deleteToken`: the paired device's token to forget, by [deviceId] or
/// by [token].
class PushTokenRemoval {
  const PushTokenRemoval({this.deviceId, this.token});

  final String? deviceId;
  final String? token;

  Map<String, Object?> toJson() => {'deviceId': ?deviceId, 'token': ?token};

  factory PushTokenRemoval.fromBody(RequestBody body) => PushTokenRemoval(
    deviceId: body.optionalString('deviceId', maxLength: 128),
    token: body.optionalString('token', maxLength: 4096),
  );
}

/// `ProfileApi.updateNotificationTransport`: the transport's settings
/// without secrets, and the keyring secrets that change. Which secret names
/// the transport takes is the host's to check.
class NotificationTransportUpdate {
  const NotificationTransportUpdate({
    required this.config,
    this.secrets = const {},
  });

  final Map<String, dynamic> config;
  final Map<String, dynamic> secrets;

  Map<String, Object?> toJson() => {'config': config, 'secrets': secrets};

  factory NotificationTransportUpdate.fromBody(RequestBody body) {
    final config = body.requireObject('config');
    final secrets = body.json['secrets'] ?? const <String, dynamic>{};
    if (secrets is! Map<String, dynamic>) {
      throw BadRequestError(field: 'secrets', expected: 'object');
    }
    return NotificationTransportUpdate(config: config, secrets: secrets);
  }
}
