/// Answers of the science routes (`ScienceApi`) whose values are plain. The
/// host writes them with `toJson`; clients read them with the `fromJson`
/// readers.
library;

import '../wire/json_fields.dart';

/// `POST /api/science/session/{sessionId}/generate-line-ratios`: the Hα,
/// OIII and SII frames the ratio maps were made from, or null when the
/// session lacks one of them.
class LineRatiosGenerated {
  const LineRatiosGenerated(this.files);

  final List<String>? files;

  Map<String, Object?> toJson() => switch (files) {
    null => const {'status': 'missingFrames'},
    final files => {'status': 'generated', 'files': files},
  };

  factory LineRatiosGenerated.fromJson(Map<String, dynamic> json) {
    const row = 'line ratios';
    return switch (requiredString(json, 'status', row)) {
      'missingFrames' => const LineRatiosGenerated(null),
      'generated' => LineRatiosGenerated(
        requiredStringList(json, 'files', row),
      ),
      final status => throw FormatException('$row.status $status is unknown'),
    };
  }
}

/// `POST /api/science/session/{sessionId}/report`: the session's science
/// report as Markdown.
class ScienceReportText {
  const ScienceReportText(this.markdown);

  final String markdown;

  Map<String, Object?> toJson() => {'markdown': markdown};

  factory ScienceReportText.fromJson(Map<String, dynamic> json) =>
      ScienceReportText(
        requiredString(json, 'markdown', 'science report', allowEmpty: true),
      );
}

/// `GET /api/science/default-session`: the session the Science tab opens
/// on, or null when there is none.
class ScienceDefaultSession {
  const ScienceDefaultSession(this.sessionId);

  final int? sessionId;

  Map<String, Object?> toJson() => {'sessionId': sessionId};

  factory ScienceDefaultSession.fromJson(Map<String, dynamic> json) =>
      ScienceDefaultSession(
        optionalInt(json, 'sessionId', 'science default session', min: 1),
      );
}
