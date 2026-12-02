/// Bodies of the `/api/transients/*` routes (`TransientApi`).
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// `GET /api/transients/tns-key`: whether the host's keyring holds the TNS
/// bot API key. The key itself never leaves the host.
class TnsApiKeyState {
  const TnsApiKeyState({required this.stored});

  final bool stored;

  Map<String, Object?> toJson() => {'stored': stored};

  factory TnsApiKeyState.fromJson(Map<String, dynamic> json) =>
      TnsApiKeyState(stored: requiredBool(json, 'stored', 'TnsApiKeyState'));
}

/// `PUT /api/transients/tns-key`: the TNS bot API key for the host to keep
/// in its keyring. Write-only: no route answers with it.
class TnsApiKeyUpdate {
  const TnsApiKeyUpdate({required this.apiKey});

  final String apiKey;

  static const apiKeyField = 'apiKey';

  Map<String, Object?> toJson() => {apiKeyField: apiKey};

  /// The key is trimmed and must not be blank.
  factory TnsApiKeyUpdate.fromBody(RequestBody body) {
    final apiKey = body.requireString(apiKeyField, maxLength: 512).trim();
    if (apiKey.isEmpty) {
      throw BadRequestError(field: apiKeyField, expected: 'a non-empty key');
    }
    return TnsApiKeyUpdate(apiKey: apiKey);
  }

  @override
  String toString() => 'TnsApiKeyUpdate(apiKey: <redacted>)';
}

/// `POST /api/transients/<id>/state`: the alert's new state, a
/// `TransientAlertState` name.
class TransientStateUpdate {
  const TransientStateUpdate({required this.state});

  final String state;

  Map<String, Object?> toJson() => {'state': state};

  factory TransientStateUpdate.fromBody(RequestBody body) =>
      TransientStateUpdate(state: body.requireString('state'));
}

/// `TransientApi.updateSettings`: the alert settings to change; an absent field
/// keeps its value. Unknown source or type names are dropped, not refused.
class TransientSettingsUpdate {
  const TransientSettingsUpdate({
    this.enabledSources,
    this.typesToMonitor,
    this.magnitudeThreshold,
    this.autoQueueMagnitude,
    this.notifyOnNew,
    this.autoQueueBright,
  });

  final List<String>? enabledSources;
  final List<String>? typesToMonitor;
  final double? magnitudeThreshold;
  final double? autoQueueMagnitude;
  final bool? notifyOnNew;
  final bool? autoQueueBright;

  Map<String, Object?> toJson() => {
    'enabledSources': ?enabledSources,
    'typesToMonitor': ?typesToMonitor,
    'magnitudeThreshold': ?magnitudeThreshold,
    'autoQueueMagnitude': ?autoQueueMagnitude,
    'notifyOnNew': ?notifyOnNew,
    'autoQueueBright': ?autoQueueBright,
  };

  factory TransientSettingsUpdate.fromBody(RequestBody body) =>
      TransientSettingsUpdate(
        enabledSources: body.optionalList<String>('enabledSources'),
        typesToMonitor: body.optionalList<String>('typesToMonitor'),
        magnitudeThreshold: body.optionalDouble('magnitudeThreshold'),
        autoQueueMagnitude: body.optionalDouble('autoQueueMagnitude'),
        notifyOnNew: body.optionalBool('notifyOnNew'),
        autoQueueBright: body.optionalBool('autoQueueBright'),
      );
}
