/// Bodies of the `/api/push/*` routes (`PushApi`).
library;

import '../wire/wire_enum.dart';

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
/// fields with its request validation (length limits, a 400 per field) and
/// the platform with [PushPlatform.fromWire].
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
}
