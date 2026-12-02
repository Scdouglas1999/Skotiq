/// Bodies of the pairing routes (`PairingApi`) a client sends to pair.
library;

import 'request_body.dart';

/// What a pairing client says about itself. Every field is optional; the
/// host fills in its own defaults for the ones left out.
class PairingClientFields {
  const PairingClientFields({
    this.deviceId,
    this.deviceName,
    this.deviceType,
    this.requestedScope,
  });

  final String? deviceId;
  final String? deviceName;
  final String? deviceType;

  /// `view`, `control`, `admin` or a resource list such as
  /// `camera:control,mount:view`.
  final String? requestedScope;

  Map<String, Object?> toJson() => {
    'deviceId': ?deviceId,
    'deviceName': ?deviceName,
    'deviceType': ?deviceType,
    'requestedScope': ?requestedScope,
  };

  factory PairingClientFields.fromBody(RequestBody body) {
    final deviceId = body.optionalString('deviceId', maxLength: 128);
    final deviceName = body.optionalString('deviceName', maxLength: 128);
    final deviceType = body.optionalString('deviceType', maxLength: 32);
    return PairingClientFields(
      deviceId: deviceId,
      deviceName: deviceName,
      deviceType: deviceType,
      requestedScope: body.optionalString('requestedScope', maxLength: 256),
    );
  }
}

/// `PairingApi.verify`: the typed pairing [code] and the client's fields.
class PairingVerifyRequest {
  const PairingVerifyRequest({
    required this.code,
    this.client = const PairingClientFields(),
  });

  final String code;
  final PairingClientFields client;

  Map<String, Object?> toJson() => {'code': code, ...client.toJson()};

  factory PairingVerifyRequest.fromBody(RequestBody body) {
    final code = body.requireString('code', maxLength: 32);
    return PairingVerifyRequest(
      code: code,
      client: PairingClientFields.fromBody(body),
    );
  }
}
