import 'notification_categories.dart';

/// One notification transport as the imaging host shows it to a linked
/// client: its stored config without the secrets, and which of its secrets
/// are set. A secret's value never leaves the host.
class HostTransportConfig {
  const HostTransportConfig({
    this.config = const {},
    this.secretsSet = const {},
    this.error,
  });

  /// The config's JSON with every secret field empty.
  final Map<String, dynamic> config;

  /// The keyring fields (`SecretField`) that hold a value on the host.
  final Set<String> secretsSet;

  /// Why the host could not read this transport's config, or null.
  final String? error;

  Map<String, dynamic> toJson() => error != null
      ? {'error': error}
      : {
          'config': config,
          'secrets': {for (final field in secretsSet) field: true},
        };

  factory HostTransportConfig.fromJson(Map<String, dynamic> json) {
    final error = json['error'];
    if (error is String) return HostTransportConfig(error: error);
    final config = json['config'];
    final secrets = json['secrets'];
    if (config is! Map<String, dynamic> || secrets is! Map) {
      throw const FormatException('Malformed notification transport entry');
    }
    return HostTransportConfig(
      config: config,
      secretsSet: {
        for (final MapEntry(:key, :value) in secrets.entries)
          if (value == true) key.toString(),
      },
    );
  }

  /// The host's transports from the body of
  /// `GET /api/settings/notification-transports`.
  static Map<NotificationTransportKind, HostTransportConfig> listFromJson(
    Map<String, dynamic> json,
  ) {
    final transports = json['transports'];
    if (transports is! Map<String, dynamic>) {
      throw const FormatException('Malformed notification transports response');
    }
    return {
      for (final MapEntry(:key, :value) in transports.entries)
        if (NotificationTransportKind.fromStorageKey(key) case final kind?)
          if (value is Map<String, dynamic>)
            kind: HostTransportConfig.fromJson(value),
    };
  }
}

/// [result] as the host returns a test send.
Map<String, dynamic> notificationResultToJson(NotificationResult result) => {
  'success': result.success,
  'skipped': result.skipped,
  if (result.error != null) 'error': result.error,
  if (result.statusCode != null) 'statusCode': result.statusCode,
};

/// A test send's outcome from the host's response body.
NotificationResult notificationResultFromJson(Map<String, dynamic> json) {
  final error = json['error'] as String?;
  final statusCode = (json['statusCode'] as num?)?.toInt();
  if (json['success'] == true) {
    return NotificationResult.ok(statusCode: statusCode);
  }
  if (json['skipped'] == true) {
    return NotificationResult.skipped(error ?? 'Nothing was sent');
  }
  return NotificationResult.fail(
    error ?? 'The imaging host did not say why the test failed',
    statusCode: statusCode,
  );
}
