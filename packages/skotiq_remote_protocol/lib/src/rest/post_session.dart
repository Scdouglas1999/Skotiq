/// Plain bodies of the post-session routes (`PostSessionApi`). The
/// integration and processing ops carry the native routine's own arguments,
/// which it reads and checks itself, so they have no class here.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

/// The host's post-session settings: the `GET` and `POST
/// /api/post-session/settings` answer, and the `POST` body.
class PostSessionSettings {
  const PostSessionSettings({required this.autoIntegrate});

  /// Integrate a session on the host when its run ends.
  final bool autoIntegrate;

  Map<String, Object?> toJson() => {'autoIntegrate': autoIntegrate};

  factory PostSessionSettings.fromJson(Map<String, dynamic> json) =>
      PostSessionSettings(
        autoIntegrate: requiredBool(
          json,
          'autoIntegrate',
          'post-session settings',
        ),
      );

  factory PostSessionSettings.fromBody(RequestBody body) =>
      PostSessionSettings(autoIntegrate: body.requireBool('autoIntegrate'));
}
