/// Bodies of the science routes (`ScienceApi`, `FirstLightApi`) whose values
/// are plain. Requests are read on the host with `fromBody`; answers are
/// written with `toJson` and read by clients with the `fromJson` readers.
library;

import '../wire/json_fields.dart';
import 'request_body.dart';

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

/// `POST /api/science/session/{sessionId}/reprocess`. An empty body
/// reprocesses the light frames that have no science yet.
class ScienceReprocessRequest {
  const ScienceReprocessRequest({this.force = false, this.lightOnly = true});

  /// Recompute frames that already have science.
  final bool force;
  final bool lightOnly;

  Map<String, Object?> toJson() => {'force': force, 'lightOnly': lightOnly};

  factory ScienceReprocessRequest.fromBody(RequestBody body) =>
      ScienceReprocessRequest(
        force: body.optionalBool('force') ?? false,
        lightOnly: body.optionalBool('lightOnly') ?? true,
      );
}

/// `POST /api/science/session/{sessionId}/export/aavso`. An empty band or
/// chart is left out.
class AavsoExportRequest {
  const AavsoExportRequest({
    required this.targetStarName,
    this.filterBand,
    this.chartId,
  });

  final String targetStarName;
  final String? filterBand;
  final String? chartId;

  Map<String, Object?> toJson() => {
    'targetStarName': targetStarName,
    if (filterBand case final band? when band.isNotEmpty) 'filterBand': band,
    if (chartId case final chart? when chart.isNotEmpty) 'chartId': chart,
  };

  factory AavsoExportRequest.fromBody(RequestBody body) => AavsoExportRequest(
    targetStarName:
        body.optionalString('targetStarName', allowEmpty: true) ?? '',
    filterBand: body.optionalString('filterBand'),
    chartId: body.optionalString('chartId'),
  );
}

/// `ScienceApi.postSessionBundle`: the spatial-map versions the client
/// already holds, per product, so the host sends only the changed rows.
class ScienceBundleRequest {
  const ScienceBundleRequest({this.spatialVersions = const {}});

  final Map<String, dynamic> spatialVersions;

  Map<String, Object?> toJson() => {'spatialVersions': spatialVersions};

  factory ScienceBundleRequest.fromBody(RequestBody body) =>
      ScienceBundleRequest(
        spatialVersions:
            body.optionalObject('spatialVersions') ?? <String, dynamic>{},
      );
}

/// `FirstLightApi.exportAavso`: the calibrated magnitude zero point of the
/// detection's frame and the standard band to report in.
class FirstLightAavsoExportRequest {
  const FirstLightAavsoExportRequest({this.magZeroPoint, this.standardBand});

  final double? magZeroPoint;
  final String? standardBand;

  Map<String, Object?> toJson() => {
    'magZeroPoint': ?magZeroPoint,
    if (standardBand case final band? when band.isNotEmpty)
      'standardBand': band,
  };

  /// A zero point that is not a number is not read as a field refusal.
  factory FirstLightAavsoExportRequest.fromBody(RequestBody body) {
    final magZeroPoint = (body.json['magZeroPoint'] as num?)?.toDouble();
    return FirstLightAavsoExportRequest(
      magZeroPoint: magZeroPoint,
      standardBand: body.optionalString('standardBand'),
    );
  }
}
